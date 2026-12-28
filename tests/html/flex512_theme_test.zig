//! What a change of the whole page costs that was made before: a theme that is a class of the root's, over a page of many kinds of elements, and
//! styles with `transition: all`. The first two tests count what is matched and computed again where nothing is new (GitHub #1983): the store of the
//! matched declarations had no room for both of the page's states, and the root's own style was not kept, so that all that is below it had another
//! parent each time. The third counts the properties that a style change looks at.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn rareOf(page: helpers.Page) !*dom.style.engine.StyleEngine.Rare {
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    return engine.rare orelse error.NoRareState;
}

fn themes() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\let sheet = ':root { --a: rgb(1, 2, 3); --b: 4px } :root.dark { --a: rgb(200, 100, 50) } .dark .box { padding: 1px }', html = '';
        \\for (let i = 0; i < 500; i++) sheet += '.k' + i + ' { width: ' + (i + 1) + 'px; color: var(--a) }';
        \\for (let i = 0; i < 500; i++) html += '<div class=box><p class=k' + i + '>word</p></div>';
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: sheet }));
        \\document.body.innerHTML = html;
        \\globalThis.styles = Array.from(document.querySelectorAll('p'), (e) => getComputedStyle(e));
        \\globalThis.turn = () => {
        \\  const dark = document.documentElement.classList.toggle('dark');
        \\  for (const style of styles) if (style.color !== (dark ? 'rgb(200, 100, 50)' : 'rgb(1, 2, 3)')) throw new Error(style.color);
        \\};
        \\for (let i = 0; i < 12; i++) turn();
    );
    const rare = try rareOf(page);
    const cache = rare_engine: {
        const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
        break :rare_engine engine.matched_properties orelse return error.NoCache;
    };
    const misses = cache.misses;
    const matched = rare.paths.matched_rules;
    try page.run("turn(); turn()");
    // Both of its states are there: no style is computed, and no rule matched, of 1,000 elements in each.
    try testing.expectEqual(0, cache.misses - misses);
    try testing.expectEqual(0, rare.paths.matched_rules - matched);
}

test "a theme that is a class of the root's is computed once for each of its two states" {
    try helpers.onFreshThread(themes);
}

fn sameLists() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\let sheet = '.y { transition: opacity 1s }', html = '';
        \\for (let i = 0; i < 300; i++) { sheet += '.list' + i + ' { width: 9px }'; html += '<div class=list' + i + '><p class=x>one</p><p class=x>two</p></div>'; }
        \\for (let i = 0; i < 20; i++) sheet += '.x { margin-left: ' + i + 'px }';
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: sheet }));
        \\document.body.innerHTML = html;
        \\for (const e of document.querySelectorAll('p')) if (getComputedStyle(e).marginLeft !== '19px') throw new Error(getComputedStyle(e).marginLeft);
    );
    // Some three hundred paths of the p elements, below as many boxes, and one list of twenty declarations and more that all of them have: it stands
    // once from where there are 2,048 of them on.
    const memo = &(try rareOf(page)).paths;
    if (memo.entries.items.len < 550 or memo.matched.items.len > 3500) std.debug.print("paths: {d}, declarations: {d}\n", .{ memo.entries.items.len, memo.matched.items.len });
    try testing.expect(memo.entries.items.len >= 550);
    try testing.expect(memo.matched.items.len <= 3500);
}

test "the declarations of elements that have the same ones stand once, wherever the elements are" {
    try helpers.onFreshThread(sameLists);
}

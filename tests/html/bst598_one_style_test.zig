//! Lane bst598 (GitHub #1086): elements that come out with one style hold one.
//!
//! The matched-properties cache gave each element that the same rules match, below a parent with the same values, a copy of the style
//! that the first one's cascade made: 300 bytes with a reference on each of its twenty groups, made and let go of again at every change
//! that resolves the element, a fifth of what an element costs that needs no cascade. In Blink such elements have the cache's
//! ComputedStyle itself.
//!
//! And a style that comes out anew has, of the groups of values that it is made of, those of the element's last one that say the same: a
//! layout that asks whether a value of its own moved (dom.layout_source `layoutValuesDiffer`) compares addresses, not 300 values, and a
//! page with two states keeps its groups once.
//!
//! Held here: how many styles a list of rows has, that what happens to one row's reaches no other row, and what two styles share.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const css = dom.style.css;
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

const NodeBase = dom.NodeBase;

/// How many styles the element children of `#list` have between them.
fn styles(page: helpers.Page) !usize {
    const document = page.browser.current_context.?.document_instance.?;
    const list = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("list"))) orelse return error.NoList;
    var seen: std.AutoHashMapUnmanaged(usize, void) = .empty;
    defer seen.deinit(testing.allocator);
    var child = (dom.instance_bridge.getNodeBase(list) orelse return error.NoList).firstChild();
    while (child) |node| : (child = node.next_sibling) {
        if (node.node_type != NodeBase.ELEMENT_NODE) continue;
        const state = dom.style.element_style.existingOf(node.registeredInstance() orelse return error.NoElement) orelse return error.NoStyleState;
        try seen.put(testing.allocator, @intFromPtr((state.cached orelse return error.NoCachedStyle).style), {});
    }
    return seen.count();
}

/// The style of the first row of `#list`, held for the caller.
fn styleOfFirst(page: helpers.Page) !*css.computed_style.ComputedStyle {
    const document = page.browser.current_context.?.document_instance.?;
    const list = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("list"))) orelse return error.NoList;
    const row = (dom.instance_bridge.getNodeBase(list) orelse return error.NoList).firstChild() orelse return error.NoRow;
    const state = dom.style.element_style.existingOf(row.registeredInstance() orelse return error.NoElement) orelse return error.NoStyleState;
    const style = (state.cached orelse return error.NoCachedStyle).style;
    style.retain();
    return style;
}

/// How many of its groups `style` has that `other` has not.
fn ownGroups(style: *const css.computed_style.ComputedStyle, other: *const css.computed_style.ComputedStyle) usize {
    var own: usize = 0;
    for (style.slots, other.slots) |a, b| own += @intFromBool(a != b);
    return own;
}

const rows =
    \\document.head.innerHTML = '<style>.row { display: block; margin: 2px; color: rgb(1, 2, 3); --own: 1px; padding: var(--own) } .odd { color: rgb(4, 5, 6) } .wide { max-width: 40px }</style>';
    \\document.body.innerHTML = '<div id="list">' + '<div class="row"></div><div class="row odd"></div>'.repeat(200) + '</div>';
    \\globalThis.row = [...document.getElementById('list').children];
    \\globalThis.of = (e, i) => { const s = getComputedStyle(e); return [s.color, s.maxWidth, s.marginTop, s.paddingTop, s.getPropertyValue('--own'), s.getPropertyValue('--x')].join('; '); };
    \\globalThis.plain = (i, x = '') => (i & 1 ? 'rgb(4, 5, 6)' : 'rgb(1, 2, 3)') + '; none; 2px; 1px; 1px; ' + x;
    \\// Every row but those that `other` names is as it was made; those are as it says.
    \\globalThis.check = (other = {}, x = '') => row.forEach((e, i) => { const want = other[i] ?? plain(i, x), got = of(e); if (got !== want) throw new Error(i + ': ' + got + ', not ' + want); });
    \\check();
;

fn oneStyle() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(rows);
    // Two kinds of rows.
    try testing.expectEqual(@as(usize, 2), try styles(page));
    // Resolved again they come out so again, whichever way it is asked for.
    try page.run("document.body.className = 'x'; check(); document.head.insertAdjacentHTML('beforeend', '<style>.x .row { opacity: 0.5 }</style>'); check();");
    try testing.expectEqual(@as(usize, 2), try styles(page));
    // A custom property that nothing reads is handed down, and what takes it stays one.
    try page.run("for (let i = 0; i < 5; i++) { document.documentElement.style.setProperty('--x', String(i)); check({}, String(i)); }");
    try testing.expectEqual(@as(usize, 2), try styles(page));
}

test "bst598 one style: rows that come out with one style hold one, also after they are resolved again and take a custom property" {
    try helpers.onFreshThread(oneStyle);
}

fn oneOfThem() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(rows);
    try page.run(
        \\// What is written to one, given to one by a rule, or moved by an effect, no other has.
        \\row[4].style.maxWidth = '7px'; check({ 4: 'rgb(1, 2, 3); 7px; 2px; 1px; 1px; ' });
        \\row[4].style.setProperty('--x', '3'); check({ 4: 'rgb(1, 2, 3); 7px; 2px; 1px; 1px; 3' });
        \\row[4].style.setProperty('--own', '9px'); check({ 4: 'rgb(1, 2, 3); 7px; 2px; 9px; 9px; 3' });
        \\row[4].removeAttribute('style'); check();
        \\row[5].classList.add('wide'); check({ 5: 'rgb(4, 5, 6); 40px; 2px; 1px; 1px; ' });
        \\const moved = row[6].animate([{ color: 'rgb(9, 9, 9)' }, { color: 'rgb(9, 9, 9)' }], { duration: 1e6, fill: 'both' });
        \\check({ 5: 'rgb(4, 5, 6); 40px; 2px; 1px; 1px; ', 6: 'rgb(9, 9, 9); none; 2px; 1px; 1px; ' });
        \\document.documentElement.style.setProperty('--x', '8');
        \\check({ 5: 'rgb(4, 5, 6); 40px; 2px; 1px; 1px; 8', 6: 'rgb(9, 9, 9); none; 2px; 1px; 1px; 8' }, '8');
        \\moved.cancel(); row[5].classList.remove('wide'); check({}, '8');
        \\// One that goes, and all of them.
        \\row.splice(8, 1)[0].remove(); row.splice(8, 1)[0].remove(); check({}, '8');
        \\const kept = getComputedStyle(row[0]); document.getElementById('list').remove(); TestUtils.gc();
        \\if (kept.color !== '') throw new Error(kept.color);
    );
}

test "bst598 one style: what is written to one row, or moves in it, no other has" {
    try helpers.onFreshThread(oneOfThem);
}

fn sharedGroups() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(rows);
    try page.run("document.head.insertAdjacentHTML('beforeend', '<style>.x .row { outline-offset: 3px } .y .row { --own: 4px }</style>'); check();");
    const was = try styleOfFirst(page);
    defer was.release();
    // One value moves: every group but its own is the one that it was.
    try page.run("document.body.className = 'x'; if (getComputedStyle(row[0]).outlineOffset !== '3px') throw new Error('outline'); check();");
    const now = try styleOfFirst(page);
    defer now.release();
    try testing.expect(now != was);
    try testing.expectEqual(@as(usize, 1), ownGroups(now, was));
    // The page's sheets change, and nothing that these rows have: no group is another one, though no style is kept from before.
    try page.run("document.head.insertAdjacentHTML('beforeend', '<style>.never { color: red }</style>'); check();");
    const again = try styleOfFirst(page);
    defer again.release();
    try testing.expectEqual(@as(usize, 0), ownGroups(again, now));
    // A custom property and the padding that reads it; the outline is as it was at first.
    try page.run("document.body.className = 'y'; for (const e of row) if (getComputedStyle(e).paddingTop !== '4px') throw new Error('padding');");
    const other = try styleOfFirst(page);
    defer other.release();
    try testing.expect(ownGroups(other, now) <= 2);
}

test "bst598 one style: a style that comes out anew has the groups of the one before it that say the same" {
    try helpers.onFreshThread(sharedGroups);
}

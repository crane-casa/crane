//! `text-box-trim` and `text-box-edge` (CSS Inline 3 6; GitHub #1495): a block's first line begins with its letters and its last one ends with them, and an inline box is as high as
//! they are. Headings and buttons of real pages are made so, with `text-box: trim-both cap alphabetic`.
//!
//! The heights are those of Arial's own numbers, 1,409 of 2,048 parts for its capitals and 1,082 for its low letters, 1,854 and 434 for its ascent and its descent; Chrome 160, Firefox 162
//! and Safari 27.3 take them from the font too, Firefox in whole px (platform/kit/html_layout/text_box_test.zig has their answers for where the edges are).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn trims() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const wrong = [], near = (what, got, want) => { if (!(Math.abs(got - want) < 0.05)) wrong.push(`${what}: ${got}, not ${want}`); }, high = (e) => e.getBoundingClientRect().height;
        \\const part = (n) => n * 32 / 2048, cap = part(1409), ex = part(1082), over = part(1854), under = part(434);
        \\document.body.innerHTML = '<style>.p { width: 400px; font: 32px/48px Arial } h1, p { margin: 0; font: inherit }</style><div class=p id=box><h1 id=h>Title</h1><p id=next>text</p></div>';
        \\near('a line', high(h), 48);
        // The property comes, changes and goes, and what is below follows.
        \\for (const [value, want] of [['trim-both cap alphabetic', cap], ['ex alphabetic', ex], ['trim-both', over + under], ['trim-both text', over + under], ['trim-both alphabetic', over],
        \\  ['trim-start cap alphabetic', cap + 48 - (48 - over - under) / 2 - over], ['trim-end cap alphabetic', (48 - over - under) / 2 + over], ['cap', cap + under], ['normal', 48]]) {
        \\  h.style.textBox = value; near(value, high(h), want); near(`below ${value}`, next.getBoundingClientRect().top - h.getBoundingClientRect().top, want); }
        // What sticks out of it is the room of its letters, and no part of the line that went (Firefox 162. Chrome 160 counts the line as it was, and Safari 27.3 nothing).
        \\h.style.overflow = 'auto'; for (const [value, want] of [['trim-both', over + under], ['trim-both cap alphabetic', cap + under], ['trim-both text alphabetic', over + under]]) {
        \\  h.style.textBox = value; near(`how far ${value} scrolls`, h.scrollHeight, Math.round(want)); } h.style.overflow = '';
        \\h.style.textBox = '';
        // One edge for all of a page, and each block says whether it is trimmed.
        \\box.style.textBoxEdge = 'cap alphabetic'; near('an edge alone', high(h), 48); h.style.textBoxTrim = 'trim-both'; near('the edge of the box around it', high(h), cap); h.style.textBoxTrim = '';
        // Asked of the box around them, the first line is the first child's and the last one the last child's, whichever these are.
        \\box.style.textBoxTrim = 'trim-both'; const above = (48 - over - under) / 2 + over - cap, below = 48 - (48 - over - under) / 2 - over;
        \\near('the first child', high(h), 48 - above); near('the last child', high(next), 48 - below); near('both children', high(box), 96 - above - below);
        \\const more = document.createElement('p'); more.textContent = 'more'; box.append(more); near('no more the last', high(next), 48); near('the last one now', high(more), 48 - below);
        \\box.prepend(more); near('no more the last one', high(more), 48 - above); near('no more the first', high(h), 48); near('the last one again', high(next), 48 - below);
        \\more.remove(); h.remove(); near('one child', high(next), cap); next.textContent = 'a b'; near('one child with another text', high(next), cap); next.style.paddingTop = '1px'; near('a padding between', high(next), 49 - below);
        \\next.style.paddingTop = ''; box.style.textBoxTrim = ''; near('no more', high(next), 48);
        // An inline box, whose line stays as it is.
        \\next.innerHTML = 'one <a id=a>two</a>'; near('an inline box', high(a), over + under); a.style.textBox = 'trim-both cap alphabetic'; near('its letters', high(a), cap); near('its line', high(next), 48);
        \\near('its place', a.getBoundingClientRect().top - next.getBoundingClientRect().top, above); a.style.padding = '3px'; near('its padding', high(a), cap + 6);
        // Lines that are made more than once, as long as one another or with no word alone at the end (`text-wrap`), are trimmed all the same: the heading of notion.com is one.
        \\box.innerHTML = '<h1 id=b style="width: 200px">a heading with some words</h1>'; const first = 48 - above, last = 48 - below;
        \\for (const wrap of ['wrap', 'balance', 'pretty']) { b.style.textWrap = wrap; b.style.textBox = ''; const lines = high(b) / 48; if (lines < 2) wrong.push(`${wrap}: ${lines} lines`);
        \\  for (const [value, want] of [['trim-start', first], ['trim-end', last], ['trim-both', first + last - 48]]) { b.style.textBox = `${value} cap alphabetic`; near(`${wrap}, ${value}`, high(b), 48 * (lines - 1) + want); } }
        \\globalThis.said = wrong.join('\n') || 'ok';
    );
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "text-box trims a heading to its capitals and its baseline, and the first and the last line of a box around some, when it comes, changes and goes (GitHub #1495)" {
    try helpers.onFreshThread(trims);
}

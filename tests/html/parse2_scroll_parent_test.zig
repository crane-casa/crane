//! `scrollParent()` (CSSOM View 7) names what an element moves with when it is scrolled (GitHub #223). It was an attribute, as in the draft, and
//! null for every element; the CSS Working Group made it an operation on 2026-02-11 (w3c/csswg-drafts#12731), as the web's tests call it. No
//! browser has it on by default: the answers are the draft's and those tests'.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn scrollParents() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: '.s { overflow: scroll; height: 50px } .holds { position: relative } .turns { transform: scale(1) }' }));
        \\document.body.innerHTML = '<p id=plain>1</p><div class=s id=outer><div class=turns><div class=s id=middle><div class=holds><div class=s id=inner>' +
        \\  '<p id=flow>1</p><b id=line>1</b><p id=absolute style="position: absolute">1</p><p id=fixed style="position: fixed">1</p><p id=none style="display: none">1</p>' +
        \\  '<div id=hidden style="overflow: hidden"><p id=in_hidden>1</p></div><div style="overflow: clip"><p id=in_clip>1</p></div>' +
        \\  '<div style="display: contents"><p id=in_contents>1</p></div></div></div></div></div><p id=alone style="position: fixed">1</p></div>' +
        \\  '<div class=turns><p id=turned style="position: fixed">1</p></div><div class=s id=light><div id=host><p id=slotted>1</p></div></div>';
        \\host.attachShadow({ mode: 'open' }).innerHTML = '<div style="overflow: scroll; height: 20px"><slot></slot><p>1</p></div>';
        \\globalThis.names = (element) => { const e = element.scrollParent(); return e ? e.id || e.localName : String(e); };
        \\globalThis.told = [plain, flow, line, absolute, fixed, none, in_hidden, in_clip, in_contents, inner, middle, outer, alone, turned, slotted, host, document.body, document.documentElement].map((e) => (e.id || e.localName) + ' ' + names(e)).join('\n');
    );
    const told = try page.evaluate("told");
    defer testing.allocator.free(told);
    try testing.expectEqualStrings(
        \\plain html
        \\flow inner
        \\line inner
        \\absolute middle
        \\fixed outer
        \\none null
        \\in_hidden hidden
        \\in_clip inner
        \\in_contents inner
        \\inner middle
        \\middle outer
        \\outer html
        \\alone null
        \\turned html
        \\slotted light
        \\host light
        \\body html
        \\html null
    , told);
    // From inside the shadow tree, its scroller is the element's own to know.
    const inside = try page.evaluate("host.shadowRoot.querySelector('p').scrollParent() === host.shadowRoot.querySelector('div')");
    defer testing.allocator.free(inside);
    try testing.expectEqualStrings("true", inside);
}

test "parse2_scroll_parent: scrollParent() names the nearest scroll container around the box, and the page's (GitHub #223)" {
    try helpers.onFreshThread(scrollParents);
}

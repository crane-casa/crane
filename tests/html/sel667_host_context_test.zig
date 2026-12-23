//! Which tree's rule wins for an element that is slotted and is a shadow host itself (CSS Cascade 5 6.1 "Context"; GitHub #924): the outer
//! context's for normal declarations and the inner one's for important ones. The element's own shadow tree is the innermost: it comes
//! after the trees of the slots that the element is assigned to, in shadow-including tree order. Chrome 160's and Firefox 162's answers.
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

test "a slotted host's own :host rule is under the ::slotted() rules of every tree that slots it, and over them when important" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const host = (css) => { const n = document.createElement('div'); n.attachShadow({ mode: 'open' }).innerHTML = '<style>' + css + '</style><slot></slot>'; return n; };
        \\  const color = (e, pseudo) => getComputedStyle(e, pseudo).color.replace(/rgb|[() ]/g, '');
        \\  // `own` in `outer`, whose tree has the slot.
        \\  const slotted = (outer, own) => { const a = host(outer), b = host(own); a.append(b); document.body.replaceChildren(a); return b; };
        \\  // `own` in an element whose slot is slotted itself, into the tree of `second`.
        \\  const passed = (first, second, own) => {
        \\    const a = host(first), b = host(second), c = host(own);
        \\    b.append(a.shadowRoot.querySelector('slot')); a.shadowRoot.append(b); a.append(c); document.body.replaceChildren(a); return c;
        \\  };
        \\  const rule = (selector, n, important) => selector + ' { color: rgb(' + n + ', ' + n + ', ' + n + ')' + (important ? ' !important' : '') + ' }';
        \\  const all = ['::slotted(*)', '::slotted(*)', ':host'];
        \\  for (const [name, got, wanted] of [
        \\    ['normal', color(slotted(rule('::slotted(*)', 2), rule(':host', 1))), '2,2,2'],
        \\    ['important', color(slotted(rule('::slotted(*)', 2, true), rule(':host', 1, true))), '1,1,1'],
        \\    ['one of them important', color(slotted(rule('::slotted(*)', 2), rule(':host', 1, true))), '1,1,1'],
        \\    ['a selector that says more', color(slotted(rule('::slotted(*)', 2), rule(':host(div):host(:not(#a))', 1))), '2,2,2'],
        \\    ['no other rule', color(slotted('', rule(':host', 1))), '1,1,1'],
        \\    ['passed on', color(passed(...all.map((s, i) => rule(s, i + 1)))), '1,1,1'],
        \\    ['passed on, the second and its own', color(passed('', rule(all[1], 2), rule(all[2], 3))), '2,2,2'],
        \\    ['passed on, its own alone', color(passed('', '', rule(all[2], 3))), '3,3,3'],
        \\    ['passed on, important', color(passed(...all.map((s, i) => rule(s, i + 1, true)))), '3,3,3'],
        \\    ['passed on, important, the first two', color(passed(rule(all[0], 1, true), rule(all[1], 2, true), '')), '2,2,2'],
        \\    ['::before', color(slotted('::slotted(*)::before { content: "a"; color: rgb(2, 2, 2) }', ':host::before { content: "b"; color: rgb(1, 1, 1) }'), '::before'), '2,2,2'],
        \\  ]) if (got !== wanted) return name + ': ' + got + ', not ' + wanted;
        \\  // The document's rules are outside of all of them.
        \\  const e = slotted(rule('::slotted(*)', 2), rule(':host', 1)), sheet = document.head.appendChild(document.createElement('style'));
        \\  sheet.textContent = 'div { color: rgb(9, 9, 9) }';
        \\  const said = color(e); sheet.remove();
        \\  return said === '9,9,9' ? 'ok' : 'the document: ' + said;
        \\})()
    );
}

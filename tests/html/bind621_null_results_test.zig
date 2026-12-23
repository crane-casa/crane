//! Lane bind621 (GitHub #621): a null that a getter or an operation answers with is V8's one null, and no handle is made for it. `el.onclick`
//! and `el.assignedSlot` of an element that has none, `document.fullscreenElement`: each made a handle of null and released it, 300 of
//! 725 to 921 instructions, where Chrome 160 takes 139 and 169 for all of the first two.
//!
//! And what this batch's other shortcuts answer: `tabIndex` by the element's name, `document.activeElement` from the document alone.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

test "a null result is the root, whatever its type is of" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (.{
        "if (el.onclick === null) k++;",
        "if (el.assignedSlot === null) k++;",
        "if (doc.fullscreenElement === null) k++;",
        "if (window.onerror === null) k++;",
        "if (doc.implementation.createDocument('', '', null).body === null) k++;",
        "if (el.getAttributeNode('none') === null) k++;",
        "if (doc.createTreeWalker(text).nextSibling() === null) k++;",
    }) |body| {
        errdefer std.debug.print("call: {s}\n", .{body});
        const before = try fixture.counter("null_results") + try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(body));
        // A direct member's null has always been the root.
        try testing.expect(try fixture.counter("null_results") + try fixture.counter("direct_member_calls") >= before + 100);
    }
}

test "tabIndex is what HTML gives an element of its name, and what its attribute says" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\  const make = (name, space) => document.createElementNS(space || 'http://www.w3.org/1999/xhtml', name);
        \\  const svg = 'http://www.w3.org/2000/svg', math = 'http://www.w3.org/1998/Math/MathML';
        \\  for (let round = 0; round < 2; round++) {
        \\    for (const name of ['a', 'area', 'button', 'frame', 'iframe', 'input', 'object', 'select', 'textarea', 'x:button', 'y:a']) is(name, make(name).tabIndex, 0);
        \\    for (const name of ['div', 'span', 'label', 'details', 'summary', 'option', 'form', 'embed', 'p', 'my-element', 'unknown', 'A', 'BUTTON', 'x:div']) is(name, make(name).tabIndex, -1);
        \\    is('svg a', make('a', svg).tabIndex, 0); is('svg button', make('button', svg).tabIndex, -1); is('svg g', make('g', svg).tabIndex, -1); is('math a', make('a', math).tabIndex, 0); is('math mi', make('mi', math).tabIndex, -1);
        \\    const details = make('details'), first = details.appendChild(make('summary')), second = details.appendChild(make('summary')); is('first summary', first.tabIndex, 0); is('second summary', second.tabIndex, -1);
        \\    details.insertBefore(make('p'), first); is('summary after another', first.tabIndex, 0); first.remove(); is('second, now first', second.tabIndex, 0); is('without details', first.tabIndex, -1);
        \\    for (const [text, want] of [['3', 3], ['-5', -5], [' 7x', 7], ['x', 0], ['', 0], ['99999999999', 0]]) { const button = make('button'); button.setAttribute('tabindex', text); is('button, ' + text, button.tabIndex, want); }
        \\    const div = make('div'); div.setAttribute('tabindex', 'x'); is('div, x', div.tabIndex, -1); div.tabIndex = 2; is('div, 2', div.tabIndex, 2);
        \\  }
        \\  return bad.length ? bad.slice(0, 8).join('\n') : 'ok';
        \\})()
    );
}

test "document.activeElement is the body, or what has the focus, as each tree sees it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + (got && got.outerHTML || got) + ', not ' + (want && want.outerHTML || want)); };
        \\  const body = document.body, input = body.appendChild(document.createElement('input')), other = body.appendChild(document.createElement('button'));
        \\  const host = body.appendChild(document.createElement('p')), shadow = host.attachShadow({ mode: 'open' }), inside = shadow.appendChild(document.createElement('input'));
        \\  const slotted = host.appendChild(document.createElement('button')); shadow.appendChild(document.createElement('slot'));
        \\  for (let round = 0; round < 3; round++) {
        \\    is('nothing', document.activeElement, body); is('nothing inside', shadow.activeElement, null);
        \\    input.focus(); is('the input', document.activeElement, input); is('not inside', shadow.activeElement, null);
        \\    other.focus(); is('the button', document.activeElement, other);
        \\    inside.focus(); is('the host of what has it', document.activeElement, host); is('itself inside', shadow.activeElement, inside);
        \\    slotted.focus(); is('a slotted one', document.activeElement, slotted); is('is not inside', shadow.activeElement, null);
        \\    input.focus(); input.remove(); is('it was removed', document.activeElement, body); body.appendChild(input); is('and put back', document.activeElement, body);
        \\    input.focus(); input.blur(); is('it was left', document.activeElement, body);
        \\  }
        \\  input.focus(); const aside = document.implementation.createHTMLDocument(''); is('another document', aside.activeElement, aside.body); aside.body.remove(); is('without a body', aside.activeElement, aside.documentElement);
        \\  aside.documentElement.remove(); is('without an element', aside.activeElement, null); is('here still', document.activeElement, input);
        \\  aside.appendChild(aside.createElement('html')).appendChild(aside.createElement('body')); aside.body.appendChild(input); is('it was adopted', document.activeElement, body); is('and has it not there', aside.activeElement, aside.body);
        \\  const xml = document.implementation.createDocument(null, 'root', null); is('no HTML', xml.activeElement, xml.documentElement);
        \\  return bad.length ? bad.slice(0, 8).join('\n') : 'ok';
        \\})()
    );
}

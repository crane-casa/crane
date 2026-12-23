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

test "a node's slot, or that it has none, is answered with no bracket" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.host = (mode, given = {}) => { const e = document.createElement('div'); e.append(document.createElement('b'), 'text', Object.assign(document.createElement('i'), { slot: 'named' })); globalThis.root = e.attachShadow({ mode, ...given }); root.innerHTML = '<p><slot></slot></p><slot name=named></slot><slot name=named></slot>'; return e; };
        \\globalThis.shown = host('open'); globalThis.slots = [...root.querySelectorAll('slot')]; globalThis.shut = host('closed'); globalThis.slotted = shown.firstChild; globalThis.word = slotted.nextSibling; globalThis.named = shown.lastChild; globalThis.hidden = shut.firstChild; 'ok'
    );
    if (counts) inline for (.{
        "if (el.assignedSlot === null) k++;",
        "if (text.assignedSlot === null) k++;",
        "if (slotted.assignedSlot === slots[0]) k++;",
        "if (word.assignedSlot === slots[0]) k++;",
        "if (named.assignedSlot === slots[1]) k++;",
        "if (hidden.assignedSlot === null) k++;",
    }) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    };
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\  named.slot = 'other'; is('of no slot', named.assignedSlot, null); const late = document.createElement('slot'); late.name = 'other'; slots[0].parentNode.prepend(late); is('of one that came', named.assignedSlot, late); late.remove(); is('and went', named.assignedSlot, null);
        \\  named.slot = ''; is('of the first', named.assignedSlot, slots[0]); slots[0].remove(); is('without it', word.assignedSlot, null); slotted.remove(); is('of no parent', slotted.assignedSlot, null);
        \\  const by_hand = host('open', { slotAssignment: 'manual' }), [first] = root.querySelectorAll('slot'), child = by_hand.firstChild; is('assigned by nobody', child.assignedSlot, null); first.assign(child); is('assigned', child.assignedSlot, first); first.assign(); is('and no more', child.assignedSlot, null);
        \\  const get = Object.getOwnPropertyDescriptor(Element.prototype, 'assignedSlot').get; is('of a text', Object.getOwnPropertyDescriptor(Text.prototype, 'assignedSlot').get.call(word), null);
        \\  for (const wrong of [document, word, {}, null]) try { get.call(wrong); bad.push('asked of ' + wrong); } catch (e) { if (!(e instanceof TypeError)) bad.push(String(e)); }
        \\  return bad.length ? bad.join('\n') : 'ok';
        \\})()
    );
}

test "an event handler attribute is what was set, and null before and after" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    if (counts) {
        // An element without a listener is asked in the binding, with no look at the map of handlers.
        const direct = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf("if (span.onclick === null) k++;"));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
    }
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\  const make = (name) => document.createElement(name), f = () => {}, g = () => {};
        \\  for (let round = 0; round < 2; round++) for (const name of ['onclick', 'oninput', 'onpointerdown', 'onanimationend', 'onscroll', 'onload', 'onerror', 'onmouseenter']) {
        \\    const e = make('div'); is(name + ' unset', e[name], null); e[name] = f; is(name + ' set', e[name], f); is(name + ' of another', make('div')[name], null); e[name] = g; is(name + ' set again', e[name], g);
        \\    e[name] = null; is(name + ' taken away', e[name], null); e.addEventListener('click', f); is(name + ' beside a listener', e[name], null); e[name] = 5; is(name + ' no object', e[name], null);
        \\    const raw = make('p'); raw.setAttribute(name, 'return 1'); is(name + ' of its attribute', typeof raw[name], 'function'); raw.removeAttribute(name); is(name + ' without it', raw[name], null);
        \\  }
        \\  // A handler that came with the markup, or with the element that was copied.
        \\  const parsed = make('div'); parsed.innerHTML = '<b onclick="return 7">b</b>'; const b = parsed.firstChild, template = make('template'); template.innerHTML = '<i onclick="return 8"></i><u></u>';
        \\  is('parsed', b.onclick && b.onclick(), 7); is('copied', b.cloneNode(true).onclick && b.cloneNode(true).onclick(), 7); is('copied with its parent', parsed.cloneNode(true).firstChild.onclick && parsed.cloneNode(true).firstChild.onclick(), 7);
        \\  const made = document.importNode(template.content, true); is('of a template', made.firstChild.onclick && made.firstChild.onclick(), 8); is('its neighbour', made.lastChild.onclick, null);
        \\  const aside = new DOMParser().parseFromString('<p onclick="return 9"></p><p onclick="return 9">', 'text/html'); is('where no script runs', aside.body.lastChild.onclick, null); const moved = document.body.appendChild(aside.body.firstChild); is('moved to where it does', moved.onclick && moved.onclick(), 9);
        \\  // Handlers of the window that its body shows.
        \\  is('body.onload', document.body.onload, null); window.onload = f; is('body.onload of the window', document.body.onload, f); document.body.onblur = g; is('window.onblur', window.onblur, g); window.onload = document.body.onblur = null; is('neither', window.onblur, null);
        \\  is('document.onclick', document.onclick, null); document.onclick = f; is('document.onclick set', document.onclick, f); document.onclick = null;
        \\  const get = Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'onclick').get;
        \\  is('no element', throwsIn(TypeError, () => get.call({})), ''); is('a text', throwsIn(TypeError, () => get.call(document.createTextNode(''))), ''); is('no receiver', throwsIn(TypeError, () => get.call(document)), '');
        \\  return bad.length ? bad.slice(0, 8).join('\n') : 'ok';
        \\})()
    );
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

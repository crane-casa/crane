//! Lane bind621 (GitHub #621): what a page asks of a node, a control and an event that is a word or a text the object has -
//! `node.nodeName`, `text.data`, `el.shadowRoot`, `el.hidden`, `el.tabIndex`, `input.value`, `event.preventDefault()` - is
//! answered from the object by the binding itself, as the first direct members are (bind621_direct_members_test.zig).
//!
//! - each call is answered once, by the direct member, and a state a member does not know is the generic callback's;
//! - the answers are what the DOM and HTML say of every kind of node, every input type and every value of an attribute: rules in
//!   the page's own script, checked in Chrome 160 too.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.made = (name, attributes = {}) => { const e = document.createElement(name); for (const key in attributes) e.setAttribute(key, attributes[key]); return e; };
    \\globalThis.host = made('div'); globalThis.shadow = host.attachShadow({ mode: 'open' }); globalThis.sealed = made('div'); sealed.attachShadow({ mode: 'closed' });
    \\globalThis.veiled = made('p', { hidden: '' }); globalThis.right = made('p', { dir: 'RTL', tabindex: ' 3x' });
    \\globalThis.box = made('input', { type: 'checkbox' }); box.checked = true;
    \\globalThis.field = made('input'); field.value = 'typed'; globalThis.named = made('input', { value: 'given' }); globalThis.empty = made('input');
    \\globalThis.greeting = new Event('hello', { cancelable: true, bubbles: true });
    \\globalThis.until = made('p', { hidden: 'until-found' }); globalThis.color = made('input', { type: 'color' }); globalThis.picked = made('input', { type: 'file' });
    \\globalThis.lines = made('input', { value: 'two\nlines' }); globalThis.attr = right.getAttributeNode('dir'); globalThis.note = document.createComment('note');
    \\'ok'
;

/// Each read or call one direct member.
const direct_calls = [_][]const u8{
    "if (el.nodeName === 'DIV') k++;",
    "if (text.nodeName === '#text') k++;",
    "if (note.nodeName === '#comment') k++;",
    "if (doc.nodeName === '#document') k++;",
    "if (loose.nodeName === '#document-fragment') k++;",
    "if (shadow.nodeName === '#document-fragment') k++;",
    "if (el.nodeValue === null) k++;",
    "if (text.nodeValue === 'one') k++;",
    "if (note.nodeValue === 'note') k++;",
    "if (span.getRootNode() === doc) k++;",
    "if (inner.getRootNode() === loose) k++;",
    "if (doc.getRootNode() === doc) k++;",
    "if (text.data === 'one') k++;",
    "if (text.length === 3) k++;",
    "if (el.namespaceURI === 'http://www.w3.org/1999/xhtml') k++;",
    "if (el.prefix === null) k++;",
    "if (el.shadowRoot === null) k++;",
    "if (host.shadowRoot === shadow) k++;",
    "if (sealed.shadowRoot === null) k++;",
    "if (el.hasAttributes()) k++;",
    "if (!span.hasAttributes()) k++;",
    "if (el.hidden === false) k++;",
    "if (veiled.hidden === true) k++;",
    "if (right.dir === 'rtl') k++;",
    "if (el.dir === '') k++;",
    "if (el.tabIndex === -1) k++;",
    "if (right.tabIndex === 3) k++;",
    "if (box.tabIndex === 0) k++;",
    "if (box.checked) k++;",
    "if (!field.checked) k++;",
    "if (!box.indeterminate) k++;",
    "if (box.type === 'checkbox') k++;",
    "if (field.type === 'text') k++;",
    "if (box.value === 'on') k++;",
    "if (field.value === 'typed') k++;",
    "if (named.value === 'given') k++;",
    "if (empty.value === '') k++;",
    "greeting.stopPropagation(); k++;",
    "greeting.stopImmediatePropagation(); k++;",
    "greeting.preventDefault(); k++;",
};

/// Answers of the generic callback: a state the member does not know, and an argument it does not take.
const generic_calls = [_][]const u8{
    "if (span.getRootNode({}) === doc) k++;",
    "if (shadow.getRootNode({ composed: true }) === host) k++;",
    "if (until.hidden === 'until-found') k++;",
    "if (attr.nodeName === 'dir') k++;",
    "if (attr.nodeValue === 'RTL') k++;",
    "if (picked.value === '') k++;",
    "if (color.value === '#000000') k++;",
    "if (lines.value === 'twolines') k++;",
};

test "each read of a node's, a control's or an event's own state is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (direct_calls) |body| {
        errdefer std.debug.print("call: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

test "a state such a member does not know, and an argument it does not take, are the generic callback's" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (generic_calls) |body| {
        errdefer std.debug.print("call: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct, try fixture.counter("direct_member_calls"));
    }
}

test "a node of every kind has the name, the value, the data and the root DOM 4.4 gives it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], xml = new DOMParser().parseFromString('<!DOCTYPE r><r xmlns:p="urn:p"><p:Mixed/><?go now?><![CDATA[raw]]><!--c-->t</r>', 'text/xml');
        \\  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg'), odd = document.createElementNS('urn:x', 'q:Odd'), long = document.createTextNode('ab\u00e9\u{1f600}'.repeat(30000));
        \\  const host = document.createElement('div'), shadow = host.attachShadow({ mode: 'open' }); shadow.append('s'); el.append(host);
        \\  const cases = [
        \\    // A node, its nodeName, its nodeValue, its data or undefined, and its root.
        \\    [doc, '#document', null, undefined, doc], [el, 'DIV', null, undefined, doc], [text, '#text', 'one', 'one', doc], [loose, '#document-fragment', null, undefined, loose], [inner, 'I', null, undefined, loose],
        \\    [xml.doctype, 'r', null, undefined, xml], [xml.documentElement, 'r', null, undefined, xml], [xml.documentElement.childNodes[0], 'p:Mixed', null, undefined, xml],
        \\    [xml.documentElement.childNodes[1], 'go', 'now', 'now', xml], [xml.documentElement.childNodes[2], '#cdata-section', 'raw', 'raw', xml], [xml.documentElement.childNodes[3], '#comment', 'c', 'c', xml],
        \\    [xml.documentElement.childNodes[4], '#text', 't', 't', xml], [svg, 'svg', null, undefined, svg], [odd, 'q:Odd', null, undefined, odd], [el.getAttributeNode('id'), 'id', 'a', undefined, el.getAttributeNode('id')],
        \\    [long, '#text', long.textContent, long.textContent, long], [shadow, '#document-fragment', null, undefined, shadow], [shadow.firstChild, '#text', 's', 's', shadow],
        \\  ];
        \\  for (let round = 0; round < 3; round++) for (const [node, name, value, data, root] of cases) {
        \\    if (node.nodeName !== name) bad.push('nodeName of ' + name + ': ' + node.nodeName);
        \\    if (node.nodeValue !== value) bad.push('nodeValue of ' + name);
        \\    if (node.data !== data || (data !== undefined && node.length !== data.length)) bad.push('data of ' + name);
        \\    if (node.getRootNode() !== root || node.getRootNode({}) !== root || node.getRootNode(undefined) !== root) bad.push('root of ' + name);
        \\  }
        \\  if (odd.namespaceURI !== 'urn:x' || odd.prefix !== 'q' || svg.namespaceURI !== 'http://www.w3.org/2000/svg' || document.createElementNS(null, 'n').namespaceURI !== null) bad.push('a namespace');
        \\  if (shadow.firstChild.getRootNode({ composed: true }) !== doc) bad.push('the composed root');
        \\  const t = document.createTextNode('one'); t.data = 'three'; t.appendData('!'); if (t.data !== 'three!' || t.length !== 6 || t.nodeValue !== 'three!') bad.push('changed data');
        \\  t.data = ''; if (t.data !== '' || t.length !== 0 || t.nodeValue !== '') bad.push('no data');
        \\  host.remove(); if (host.getRootNode() !== host || shadow.getRootNode({ composed: true }) !== host) bad.push('a host taken out');
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 6).join('; ');
        \\})()
    );
}

test "hidden, dir and tabIndex are what HTML makes of the attribute and of the element" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], same = (what, got, want) => { if (!Object.is(got, want)) bad.push(what + ': ' + got + ', not ' + want); };
        \\  const e = document.createElement('p');
        \\  for (const [value, hidden] of [[null, false], ['', true], ['hidden', true], ['false', true], ['until-found', 'until-found'], ['UNTIL-found', 'until-found'], ['until-found ', true], ['until-foun', true]]) {
        \\    if (value === null) e.removeAttribute('hidden'); else e.setAttribute('hidden', value);
        \\    for (let i = 0; i < 3; i++) same('hidden=' + value, e.hidden, hidden);
        \\  }
        \\  for (const [value, dir] of [[null, ''], ['', ''], ['ltr', 'ltr'], ['LTR', 'ltr'], ['rtl', 'rtl'], ['Auto', 'auto'], [' rtl', ''], ['x', '']]) {
        \\    if (value === null) e.removeAttribute('dir'); else e.setAttribute('dir', value);
        \\    for (let i = 0; i < 3; i++) same('dir=' + value, e.dir, dir);
        \\  }
        \\  // HTML 6.6.3 tabIndex: the attribute's integer, else by the element.
        \\  const zero = ['a', 'area', 'button', 'frame', 'iframe', 'input', 'object', 'select', 'textarea'];
        \\  for (const tag of [...zero, 'div', 'span', 'label', 'option', 'summary', 'details', 'x-e']) {
        \\    const made = document.createElement(tag), own = zero.includes(tag) ? 0 : -1;
        \\    same(tag, made.tabIndex, own);
        \\    for (const [value, index] of [['5', 5], ['-1', -1], [' 7x', 7], ['', own], ['x', own], ['99999999999', own]]) { made.setAttribute('tabindex', value); same(tag + ' tabindex=' + value, made.tabIndex, index); }
        \\  }
        \\  const details = document.createElement('details'); details.innerHTML = 'text<p></p><summary>one</summary><summary>two</summary>';
        \\  same('a summary', details.children[1].tabIndex, 0); same('the second summary', details.children[2].tabIndex, -1);
        \\  details.children[1].remove(); same('the summary that is first now', details.children[1].tabIndex, 0);
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 6).join('; ');
        \\})()
    );
}

test "an input's type, value, checkedness and indeterminate state are the control's, whatever changed it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], same = (what, got, want) => { for (let i = 0; i < 2; i++) if (got() !== want) { bad.push(what + ': ' + got() + ', not ' + want); return; } };
        \\  const types = ['hidden', 'text', 'search', 'tel', 'url', 'email', 'password', 'date', 'month', 'week', 'time', 'datetime-local', 'number', 'range', 'color', 'checkbox', 'radio', 'file', 'submit', 'image', 'reset', 'button'];
        \\  const on = ['checkbox', 'radio'], kept = ['hidden', 'submit', 'image', 'reset', 'button'], strips = ['text', 'search', 'tel', 'password'];
        \\  for (const type of types) {
        \\    const e = document.createElement('input'); e.setAttribute('type', type.toUpperCase());
        \\    same(type, () => e.type, type);
        \\    same('no value of ' + type, () => e.value, on.includes(type) ? 'on' : type === 'range' ? '50' : type === 'color' ? '#000000' : '');
        \\    e.setAttribute('value', 'a\nb');
        \\    if (on.includes(type) || kept.includes(type)) same('value of ' + type, () => e.value, 'a\nb');
        \\    if (strips.includes(type)) { same('stripped value of ' + type, () => e.value, 'ab'); e.value = 'typed'; same('a dirty value of ' + type, () => e.value, 'typed'); e.setAttribute('value', 'other'); same('still dirty ' + type, () => e.value, 'typed'); }
        \\    if (kept.includes(type)) { e.value = 'set'; same('a value set on ' + type, () => e.getAttribute('value') + e.value, 'setset'); }
        \\    same('checked of ' + type, () => e.checked, false); e.setAttribute('checked', ''); same('checked by its attribute, ' + type, () => e.checked, true);
        \\    e.checked = false; same('unchecked, ' + type, () => e.checked, false); e.indeterminate = true; same('indeterminate ' + type, () => e.indeterminate, true);
        \\  }
        \\  const e = document.createElement('input'); same('no type', () => e.type, 'text'); e.type = 'nonsense'; same('an unknown type', () => e.type, 'text');
        \\  e.value = 'typed'; e.type = 'hidden'; same('a dirty value kept as the attribute', () => e.value, 'typed'); e.type = 'text'; e.setAttribute('value', 'x'); same('and back', () => e.value, 'x');
        \\  const form = document.createElement('form'); form.append(e); e.value = 'dirty'; form.reset(); same('after a reset', () => e.value, 'x');
        \\  e.value = 'v'.repeat(70000); same('a very long value', () => e.value.length, 70000);
        \\  const radios = ['a', 'b'].map((value) => Object.assign(document.createElement('input'), { type: 'radio', name: 'r', value })); form.append(...radios);
        \\  radios[0].checked = true; radios[1].checked = true; same('a group', () => radios.map((r) => r.checked).join(), 'false,true');
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 6).join('; ');
        \\})()
    );
}

test "stopPropagation, stopImmediatePropagation and preventDefault do to a dispatch what DOM 2.2 says" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  const run = (first, options = {}) => { const seen = [], a = document.createElement('div'), b = a.appendChild(document.createElement('b')); b.addEventListener('e', (e) => { seen.push('b1'); first(e); }, options); b.addEventListener('e', () => seen.push('b2')); a.addEventListener('e', () => seen.push('a'));
        \\    const event = new Event('e', { bubbles: true, cancelable: true }); const answer = b.dispatchEvent(event); return seen.join() + ' ' + answer + ' ' + event.defaultPrevented + ' ' + event.cancelBubble; };
        \\  for (let i = 0; i < 40; i++) {
        \\    if (run(() => {}) !== 'b1,b2,a true false false') bad.push('nothing');
        \\    if (run((e) => e.stopPropagation()) !== 'b1,b2 true false false') bad.push('stopPropagation');
        \\    if (run((e) => e.stopImmediatePropagation()) !== 'b1 true false false') bad.push('stopImmediatePropagation');
        \\    if (run((e) => e.preventDefault()) !== 'b1,b2,a false true false') bad.push('preventDefault');
        \\    if (run((e) => e.preventDefault(), { passive: true }) !== 'b1,b2,a true false false') bad.push('preventDefault in a passive listener');
        \\  }
        \\  const fixed = new Event('e'); fixed.preventDefault(); if (fixed.defaultPrevented || !fixed.returnValue) bad.push('an event that is not cancelable');
        \\  const event = new Event('e', { cancelable: true }); event.stopPropagation(); event.preventDefault(); if (!event.cancelBubble || !event.defaultPrevented || event.returnValue) bad.push('outside a dispatch');
        \\  if (event.stopPropagation() !== undefined || event.preventDefault() !== undefined) bad.push('a value');
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].join('; ');
        \\})()
    );
}

//! Lane bind621 (GitHub #621): an attribute that reflects a content attribute - `el.title`, `input.disabled`, `td.colSpan`, some
//! 270 of them - is read from the element by the binding itself (dom.reflection.Direct, codegen writer.zig): no DOM-algorithm
//! bracket, no copy of the text, no instance looked up. `el.title` was 500 instructions, Chrome 160's 129.
//!
//! - each read is answered once, by the direct member;
//! - what is read is what HTML 2.6.1 makes of the content attribute, for each type and each limit, however the attribute was
//!   changed: a model of the rules in the page's own script, over every kind of value, checked in Chrome 160 too.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.made = (name, attributes = {}) => { const e = document.createElement(name); for (const key in attributes) e.setAttribute(key, attributes[key]); return e; };
    \\globalThis.titled = made('div', { title: 'a title', lang: 'en' }); globalThis.bare = made('div');
    \\globalThis.img = made('img', { alt: 'a picture', ismap: '', hspace: '4' });
    \\globalThis.input = made('input', { placeholder: 'here', disabled: '', maxlength: '9', size: '7' });
    \\globalThis.cell = made('td', { colspan: '2' }); globalThis.ol = made('ol', { start: '-3', reversed: '' });
    \\globalThis.link = made('a', { target: '_blank', rel: 'next' }); globalThis.label = made('label', { for: 'x' });
    \\globalThis.script = made('script', { type: 'text/plain', defer: '' }); globalThis.meta = made('meta', { 'http-equiv': 'refresh' });
    \\'ok'
;

/// Each read one direct member.
const reads = [_][]const u8{
    "if (titled.title === 'a title') k++;",
    "if (bare.title === '') k++;",
    "if (titled.lang === 'en') k++;",
    "if (img.alt === 'a picture') k++;",
    "if (img.isMap) k++;",
    "if (img.hspace === 4) k++;",
    "if (input.placeholder === 'here') k++;",
    "if (input.disabled) k++;",
    "if (!input.required) k++;",
    "if (input.maxLength === 9) k++;",
    "if (input.minLength === -1) k++;",
    "if (input.size === 7) k++;",
    "if (cell.colSpan === 2) k++;",
    "if (cell.rowSpan === 1) k++;",
    "if (ol.start === -3) k++;",
    "if (ol.reversed) k++;",
    "if (link.target === '_blank') k++;",
    "if (link.rel === 'next') k++;",
    "if (link.download === '') k++;",
    "if (label.htmlFor === 'x') k++;",
    "if (script.type === 'text/plain') k++;",
    "if (script.defer) k++;",
    "if (!script.noModule) k++;",
    "if (meta.httpEquiv === 'refresh') k++;",
};

test "each read of a reflected attribute is answered from the element, once, outside the DOM-algorithm bracket" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (reads) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const direct = if (counts) try fixture.counter("direct_member_calls") else 0;
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        if (!counts) continue;
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

test "a reflected attribute is what HTML 2.6.1 makes of its content attribute, whatever that is and however it came" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  // HTML 2.3.4.1, the rules for parsing integers, and 2.3.4.2, non-negative ones.
        \\  const integer = (text) => { const m = /^[\t\n\f\r ]*([+-]?[0-9]+)/.exec(text); return m === null ? null : Number(m[1]); };
        \\  const natural = (text) => { const n = integer(text); return n === null || n < 0 ? null : n; };
        \\  const kinds = {
        \\    string: (text) => text ?? '',
        \\    boolean: (text) => text !== null,
        \\    // A long with a default, and one limited to non-negative numbers.
        \\    long: (text, { otherwise = 0 }) => { const n = text === null ? null : integer(text); return n !== null && n >= -2147483648 && n <= 2147483647 ? n + 0 : otherwise; },
        \\    length: (text) => { const n = text === null ? null : natural(text); return n !== null && n <= 2147483647 ? n + 0 : -1; },
        \\    unsigned: (text, { least = 0, most = 2147483647, clamp = false, otherwise = least }) => {
        \\      const n = text === null ? null : natural(text);
        \\      if (n !== null && n >= least && n <= most) return n + 0;
        \\      return n !== null && clamp ? (n < least ? least : most) : otherwise;
        \\    },
        \\  };
        \\  const members = [
        \\    ['div', 'title', 'title', 'string'], ['div', 'lang', 'lang', 'string'], ['div', 'accessKey', 'accesskey', 'string'], ['img', 'alt', 'alt', 'string'],
        \\    ['img', 'useMap', 'usemap', 'string'], ['img', 'isMap', 'ismap', 'boolean'], ['img', 'hspace', 'hspace', 'unsigned'], ['img', 'srcset', 'srcset', 'string'],
        \\    ['input', 'placeholder', 'placeholder', 'string'], ['input', 'disabled', 'disabled', 'boolean'], ['input', 'required', 'required', 'boolean'],
        \\    ['input', 'readOnly', 'readonly', 'boolean'], ['input', 'defaultValue', 'value', 'string'], ['input', 'defaultChecked', 'checked', 'boolean'],
        \\    ['input', 'maxLength', 'maxlength', 'length'], ['input', 'minLength', 'minlength', 'length'], ['input', 'size', 'size', 'unsigned', { least: 1, otherwise: 20 }],
        \\    ['td', 'colSpan', 'colspan', 'unsigned', { least: 1, most: 1000, clamp: true, otherwise: 1 }], ['td', 'rowSpan', 'rowspan', 'unsigned', { least: 0, most: 65534, clamp: true, otherwise: 1 }],
        \\    ['col', 'span', 'span', 'unsigned', { least: 1, most: 1000, clamp: true, otherwise: 1 }], ['textarea', 'cols', 'cols', 'unsigned', { least: 1, otherwise: 20 }],
        \\    ['textarea', 'rows', 'rows', 'unsigned', { least: 1, otherwise: 2 }], ['ol', 'start', 'start', 'long', { otherwise: 1 }], ['ol', 'reversed', 'reversed', 'boolean'],
        \\    ['li', 'value', 'value', 'long'], ['a', 'target', 'target', 'string'], ['a', 'rel', 'rel', 'string'], ['a', 'download', 'download', 'string'], ['a', 'name', 'name', 'string'],
        \\    ['area', 'alt', 'alt', 'string'], ['label', 'htmlFor', 'for', 'string'], ['script', 'type', 'type', 'string'], ['script', 'defer', 'defer', 'boolean'],
        \\    ['script', 'noModule', 'nomodule', 'boolean'], ['script', 'htmlFor', 'for', 'string'], ['script', 'integrity', 'integrity', 'string'], ['meta', 'content', 'content', 'string'],
        \\    ['meta', 'httpEquiv', 'http-equiv', 'string'], ['form', 'acceptCharset', 'accept-charset', 'string'], ['form', 'noValidate', 'novalidate', 'boolean'],
        \\    ['option', 'defaultSelected', 'selected', 'boolean'], ['details', 'open', 'open', 'boolean'], ['slot', 'name', 'name', 'string'], ['iframe', 'allow', 'allow', 'string'],
        \\    ['iframe', 'name', 'name', 'string'], ['table', 'border', 'border', 'string'], ['frame', 'noResize', 'noresize', 'boolean'], ['video', 'controls', 'controls', 'boolean'],
        \\  ];
        \\  const values = [null, '', '0', '1', '5', ' 7', '\t\n8x', '-0', '-3', '+6', '- 3', 'x', '3.9', '1000', '1001', '65534', '65535', '2147483647', '2147483648', '-2147483648', '-2147483649', '99999999999999999999',
        \\    '\u000b7', '\u00a07', '\u06607', 'Hello, W\u00f6rld \u{1f600}', 'a'.repeat(300), '  spaces  ', '\0'];
        \\  const bad = [];
        \\  for (const [tag, name, attribute, kind, limits = {}] of members) {
        \\    if (!(name in document.createElement(tag))) { bad.push(tag + '.' + name + ' is missing'); continue; }
        \\    const e = document.createElement(tag);
        \\    const check = (text, when) => { const want = kinds[kind](text, limits); for (let i = 0; i < 3; i++) if (!Object.is(e[name], want)) { bad.push(tag + '.' + name + ' of ' + JSON.stringify(text) + ' ' + when + ': ' + e[name] + ', not ' + want); return; } };
        \\    check(null, 'at first');
        \\    // An attribute of the same local name in a namespace is another one.
        \\    e.setAttributeNS('urn:other', 'p:' + attribute, '5'); check(null, 'in a namespace');
        \\    for (const text of values) { if (text === null) e.removeAttribute(attribute); else e.setAttribute(attribute, text); check(text, 'set'); }
        \\    e.setAttribute('data-x', '1'); e.className = 'c'; check('\0', 'after others');
        \\    e.getAttributeNode(attribute).value = '12'; check('12', 'by its Attr');
        \\    check(e.cloneNode().getAttribute(attribute), 'cloned');
        \\    e.toggleAttribute(attribute); check(null, 'toggled');
        \\    e.setAttributeNS(null, attribute, '13'); check('13', 'by setAttributeNS');
        \\  }
        \\  return bad.length === 0 ? 'ok' : bad.length + ': ' + bad.slice(0, 5).join('; ');
        \\})()
    );
}

test "a reflected attribute has its own brand: another interface's element, an heir and a stranger throw a TypeError" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\{
        \\const bad = [];
        \\const members = [[HTMLElement, 'title', titled, 'a title'], [HTMLInputElement, 'disabled', input, true], [HTMLTableCellElement, 'colSpan', cell, 2]];
        \\const svg = document.createElementNS('http://www.w3.org/2000/svg', 'g');
        \\for (const [type, name, own, value] of members) {
        \\  const read = get(type.prototype, name);
        \\  if (read.call(own) !== value) bad.push(name);
        \\  for (const other of [svg, Object.create(own), type.prototype, {}, null, new Proxy(own, {})]) if (throwsIn(TypeError, () => read.call(other))) bad.push(name + ' of ' + other);
        \\  if (type !== HTMLElement && throwsIn(TypeError, () => read.call(titled))) bad.push(name + ' of a div');
        \\}
        \\bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
}

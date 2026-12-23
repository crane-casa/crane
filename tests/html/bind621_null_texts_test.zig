//! Lane bind621 (GitHub #829): null for a text that WebIDL marks [LegacyNullToEmptyString] is the empty string, wherever the IDL has one.
//!
//! WebIDL 3.2.10, DOMString: "If V is null and the conversion is to an IDL type associated with the [LegacyNullToEmptyString] extended
//! attribute, then return the DOMString value that represents the empty string", before ToString is asked. The IDL has it in four kinds of
//! place: a required argument (`setProperty`'s value, `createDocument`'s qualified name), an optional argument (`setProperty`'s priority
//! and `window.open`'s features, and no other), a text attribute's value, and an arm of a union's (`innerHTML`). Every other text makes
//! "null" of it.
const std = @import("std");
const testing = std.testing;
const Fixture = @import("bind621_page.zig").Fixture;

/// Each row's `f` is run and answers with what it left; `rows` is [name, f, wanted].
const run_rows =
    \\ const wrong = [];
    \\ for (const [name, f, wanted] of rows) {
    \\   let got; try { got = String(f()); } catch (e) { got = 'threw ' + e.name; }
    \\   if (got !== wanted) wrong.push(name + ': [' + got + '], not [' + wanted + ']');
    \\ }
    \\ return wrong.join('; ') || 'ok'; })()
;

test "null is the empty string for a text argument that says so, required or optional, and undefined is what the argument has without it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\ const e = document.createElement('div');
        \\ const set = (...given) => () => { e.setAttribute('style', 'color: white'); e.style.setProperty(...given); return e.style.cssText; };
        \\ const root = (name) => () => { const r = document.implementation.createDocument(null, name).documentElement; return r && r.nodeName; };
        \\ const bars = (...features) => () => { const w = window.open('about:blank', '', ...features), seen = w.toolbar.visible; w.close(); return seen; };
        \\ const rows = [
        \\  ['priority null', set('color', 'red', null), 'color: red;'], ['priority undefined', set('color', 'red', undefined), 'color: red;'],
        \\  ['priority empty', set('color', 'red', ''), 'color: red;'], ['no priority', set('color', 'red'), 'color: red;'],
        \\  ['important', set('color', 'red', 'important'), 'color: red !important;'], ['IMPORTANT', set('color', 'red', 'IMPORTANT'), 'color: red !important;'],
        \\  ['the text null', set('color', 'red', 'null'), 'color: white;'], ['a number', set('color', 'red', 1), 'color: white;'],
        \\  ['false', set('color', 'red', false), 'color: white;'], ['an object', set('color', 'red', { toString: () => 'important' }), 'color: red !important;'],
        \\  ['an object that is null', set('color', 'red', { toString: () => null }), 'color: white;'],
        \\  ['value null', set('color', null), ''], ['both null', set('color', null, null), ''], ['value undefined', set('color', undefined), 'color: white;'],
        \\  ['value an object', set('color', { toString: () => 'blue' }), 'color: blue;'],
        \\  ['no name', root(null), 'null'], ['the name null', root('null'), 'null'], ['an empty name', root(''), 'null'], ['a name', root('a'), 'a'],
        \\  ['features null', bars(null), 'true'], ['no features', bars(), 'true'], ['features empty', bars(''), 'true'],
        \\  ['features undefined', bars(undefined), 'true'], ['the features null', bars('null'), 'false'], ['popup', bars('popup'), 'false'],
        \\ ];
        \\ if (document.implementation.createDocument(null, null).documentElement !== null) return 'a document of no name has an element';
        \\ if (document.implementation.createDocument(null, 'null').documentElement === null) return 'a document of the name null has no element';
    ++ "\n" ++ run_rows);
}

test "null is the empty string for the value of an attribute that says so, a text's or a union's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\ const el = (tag) => document.body.appendChild(document.createElement(tag));
        \\ const to = (object, name, before, value) => () => { object[name] = before; object[name] = value; return object[name]; };
        \\ const div = el('div'), shadow = div.attachShadow({ mode: 'open' }), sheet = new CSSStyleSheet();
        \\ const outer = (value) => () => { const parent = el('div'); parent.innerHTML = '<b></b>'; parent.firstChild.outerHTML = value; return parent.innerHTML; };
        \\ const outerText = (value) => () => { const parent = el('div'); parent.innerHTML = '<b></b>'; parent.firstChild.outerText = value; return parent.innerHTML; };
        \\ const rows = [
        \\  ['data', to(document.createTextNode(''), 'data', 'a', null), ''], ['textarea', to(el('textarea'), 'value', 'a', null), ''],
        \\  ['input', to(el('input'), 'value', 'a', null), ''], ['innerText', to(el('p'), 'innerText', 'a', null), ''], ['outerText', outerText(null), ''],
        \\  ['a color', to(div.style, 'color', 'red', null), ''], ['a dashed name', to(div.style, 'background-color', 'red', null), ''],
        \\  ['cssFloat', to(div.style, 'cssFloat', 'left', null), ''], ['margin', to(div.style, 'margin', '1px', null), ''],
        \\  ['mediaText', to(sheet.media, 'mediaText', 'print', null), ''], ['bgColor', to(document, 'bgColor', 'red', null), ''],
        \\  ['text', to(document.body, 'text', 'red', null), ''], ['link', to(document.body, 'link', 'red', null), ''],
        \\  ['a table', to(el('table'), 'cellPadding', '1', null), ''], ['a cell', to(el('td'), 'bgColor', 'red', null), ''], ['a font', to(el('font'), 'color', 'red', null), ''],
        \\  ['an image', to(el('img'), 'border', '1', null), ''], ['a frame', to(document.createElement('iframe'), 'marginWidth', '1', null), ''],
        \\  ['innerHTML', to(el('div'), 'innerHTML', 'a', null), ''], ['outerHTML', outer(null), ''], ['a shadow root', to(shadow, 'innerHTML', 'a', null), ''],
        \\  ['a script', to(document.createElement('script'), 'innerText', 'a', null), ''],
        \\  ['the text null', to(el('div'), 'innerHTML', 'a', 'null'), 'null'], ['undefined', to(document.createTextNode(''), 'data', 'a', undefined), 'undefined'],
        \\ ];
    ++ "\n" ++ run_rows);
}

test "null is the text null for every other text" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\ const e = document.createElement('a'), params = new URLSearchParams();
        \\ const rows = [
        \\  ['setAttribute', () => (e.setAttribute('x', null), e.getAttribute('x')), 'null'], ['title', () => (e.title = null, e.title), 'null'],
        \\  ['className', () => (e.className = null, e.className), 'null'], ['a text node', () => document.createTextNode(null).data, 'null'],
        \\  ['append', () => (params.append('a', null), params.get('a')), 'null'], ['URL', () => new URL(null, 'http://a.test/').href, 'http://a.test/null'],
        \\  ['cssText', () => (e.style.cssText = 'color: red', e.style.cssText = null, e.style.cssText), ''], ['escape', () => CSS.escape(null), 'null'],
        \\  ['textContent', () => (e.textContent = 'a', e.textContent = null, e.textContent), ''],
        \\ ];
    ++ "\n" ++ run_rows);
}

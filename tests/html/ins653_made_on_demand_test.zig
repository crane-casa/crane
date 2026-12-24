//! ins653 (GitHub #963): what an element keeps beside its attributes and its children - a control's value, an image's load, a
//! form's names, a script's flags, a link's sheet, a template's contents - is made when something is first written there or asked of
//! it. Until then the element answers as one whose state stands and is as it was made.
//!
//! - Every member of the interface's own, the pseudo-classes, what a form sends and resets, what a copy says and what markup it
//!   gives: asked of a new element each, and of one like it whose state was made first by a step that changes nothing.
//! - A form that has no child and stands in no document names the controls that the parser gave it beside its table.
//! - A template's contents: one fragment, in the inert document of the document the template is in when they are first asked for.
const std = @import("std");
const testing = std.testing;
const native_read_page = @import("native_read_page.zig");
const Page = native_read_page.Page;

fn run(page: Page, source: []const u8) !void {
    const held = try page.browser.evaluateScript(source);
    held.release();
}

fn expectText(page: Page, expected: []const u8, source: []const u8) !void {
    const found = try page.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(found);
    try testing.expectEqualStrings(expected, found);
}

const compare =
    \\const show = (v, deep = 1) => v === null || (typeof v !== 'object' && typeof v !== 'function') ? typeof v + ' ' + String(v) : typeof v === 'function' ? 'function' : (v.constructor?.name ?? 'object') + (deep ? '{' + membersOf(v, Object.prototype).map((m) => m[0] + ':' + of(() => m[1].call(v), 0)) + '}' : '');
    \\const of = (read, deep = 1) => { try { return show(read(), deep); } catch (e) { return 'throws ' + e.name; } };
    \\const membersOf = (thing, end) => { const out = []; for (let p = Object.getPrototypeOf(thing); p && p !== end; p = Object.getPrototypeOf(p)) for (const name of Object.getOwnPropertyNames(p)) { const get = Object.getOwnPropertyDescriptor(p, name).get; if (get) out.push([name, get]); } return out; };
    \\const inForm = (e) => { const f = document.createElement('form'); f.append(e); return f; };
    \\const asked = {
    \\  ...Object.fromEntries(['checked', 'default', 'valid', 'invalid', 'indeterminate', 'placeholder-shown', 'read-only', 'read-write', 'required', 'optional', 'in-range', 'out-of-range', 'enabled', 'disabled', 'open', 'modal', 'popover-open', 'user-valid', 'user-invalid', 'empty'].map((c) => [':' + c, (e) => e.matches(':' + c)])),
    \\  checkValidity: (e) => e.checkValidity(), sent: (e) => JSON.stringify([...new FormData(inForm(e))]), resets: (e) => { const f = inForm(e); f.reset(); return [e.value, e.checked, e.selected].join(); },
    \\  outer: (e) => e.outerHTML, html: (e) => e.getHTML(), copy: (e) => e.cloneNode(true).outerHTML, copied: (e) => { const c = e.cloneNode(true); return [c.value, c.checked, c.selected, c.width, c.content?.childNodes.length].join(); },
    \\  imported: (e) => { const c = document.importNode(e, true); return [c.value, c.checked, c.selected, c.content?.childNodes.length].join(); }, equal: (e) => e.isEqualNode(e.cloneNode(true)),
    \\  typed: (e) => { e.type = 'text'; const a = e.value; e.type = 'checkbox'; const b = e.value; e.type = 'number'; return [a, b, e.value].join(); }, given: (e) => { e.setAttribute('value', '5'); return e.value; }, checks: (e) => { e.setAttribute('checked', ''); return e.checked; },
    \\  filled: (e) => { e.textContent = 'text'; return [e.value, e.text, e.textLength].join(); }, marked: (e) => { e.innerHTML = '<b>x</b>'; return e.innerHTML + e.childNodes.length; }, step: (e) => { e.stepUp(); return e.value; }, picks: (e) => { e.select(); return e.selectionStart; },
    \\  ranged: (e) => { e.setRangeText('abc'); return e.value; }, pixels: (e) => e.toDataURL().length, adopts: (e) => { document.implementation.createHTMLDocument('').adoptNode(e); return [e.ownerDocument === document, e.content?.ownerDocument === document, e.value].join(); },
    \\  shown: (e) => { document.body.append(e); const out = [e.isConnected, e.value, e.disabled, e.complete, e.sheet === undefined, document.querySelectorAll(':enabled').length].join(); e.remove(); return out; }, named: (e) => [e.x, 'x' in e, e.length, e[0]].join(),
    \\};
    \\// Each makes the state of its kind of element and leaves it as it was.
    \\const makes = { input: (e) => { e.setCustomValidity('x'); e.setCustomValidity(''); }, textarea: (e) => { e.setCustomValidity('x'); e.setCustomValidity(''); }, form: (e) => e.elements.length, fieldset: (e) => { e.setCustomValidity('x'); e.setCustomValidity(''); }, output: (e) => { e.setCustomValidity('x'); e.setCustomValidity(''); },
    \\  img: (e) => e.decode().catch(() => 0), canvas: (e) => { const w = e.getAttribute('width'); e.width = 5; w === null ? e.removeAttribute('width') : e.setAttribute('width', w); }, option: (e) => e.index, style: (e) => { e.append(''); e.firstChild.remove(); }, link: (e) => { document.body.append(e); e.remove(); }, script: (e) => { document.body.append(e); e.remove(); }, template: (e) => e.content, meter: (e) => e.labels, progress: (e) => e.labels, dialog: (e) => e.returnValue = '', details: (e) => 0, source: (e) => 0, optgroup: (e) => 0 };
    \\const attributes = [{}, { id: 'x', name: 'x', class: 'c' }, { value: '7', name: 'n' }, { type: 'checkbox', checked: '', name: 'n' }, { type: 'number', value: '3', min: '1', max: '2', name: 'n' }, { type: 'range', value: '7', name: 'n' }, { type: 'radio', name: 'n', value: 'r', required: '' }, { type: 'file', name: 'n' }, { type: 'submit' }, { type: 'date', value: '2026-12-23', name: 'n' }, { type: 'image', alt: 'a' },
    \\  { type: 'color', value: '#ff0000', name: 'n' }, { width: '20', height: '10', src: 'data:,x' }, { open: '', disabled: '', required: '' }, { label: 'l', selected: '', value: 'v' }, { max: '10', value: '4', placeholder: 'p', readonly: '' }];
    \\globalThis.differences = () => {
    \\  const out = [], tags = Object.keys(makes); let asks = 0;
    \\  for (const tag of tags) for (const given of attributes) {
    \\    if (!['input', 'option', 'meter', 'progress', 'img', 'canvas'].includes(tag) && attributes.indexOf(given) > 2 && attributes.indexOf(given) !== 13) continue;
    \\    const make = () => { const e = document.createElement(tag); for (const name in given) e.setAttribute(name, given[name]); return e; };
    \\    const all = { ...asked }; for (const [name, get] of membersOf(make(), HTMLElement.prototype)) all['.' + name] = (e) => get.call(e);
    \\    for (const name in all) {
    \\      const other = make(); makes[tag](other); asks++;
    \\      const fresh = of(() => all[name](make())), made = of(() => all[name](other));
    \\      if (fresh !== made) out.push(tag + ' ' + JSON.stringify(given) + ' ' + name + ': ' + fresh + ' and not ' + made);
    \\    }
    \\  }
    \\  return asks > 3000 ? out.slice(0, 20).join('\n') || 'none' : asks + ' asks';
    \\};
;

fn answersAlike(page: Page) !void {
    try run(page, "{" ++ compare ++ "}");
    try expectText(page, "none", "differences()");
}

test "an element nobody wrote anything to answers as one whose state was made" {
    try native_read_page.onPage(answersAlike);
}

fn givenByTheParser(page: Page) !void {
    // The parser puts the form beside the row and gives it the row's controls (HTML 13.2.6.4.9 "in table"): the form has no child.
    // They stay its own while they are in one tree with it, in a document or not.
    try expectText(page, "0 false true true 1 true null undefined",
        \\(() => { const table = new DOMParser().parseFromString('<table><form><tr><td><input name=n></table>', 'text/html').querySelector('table'); table.remove();
        \\const f = table.querySelector('form'), i = table.querySelector('input'), named = f.n === i, has = 'n' in f, out = [f.childNodes.length, f.isConnected, named, has, f.elements.length, i.form === f];
        \\i.remove(); out.push(i.form, f.elements.n); return out.map(String).join(' '); })()
    );
}

test "a form with no child in no document names the controls that the parser gave it" {
    try native_read_page.onPage(givenByTheParser);
}

fn contentsWhenAsked(page: Page) !void {
    // The same fragment each time, in one inert document for all of a document's templates; and after the template went to
    // another document and nobody had asked, in that one's.
    try expectText(page, "true true true true true",
        \\(() => { const a = document.createElement('template'), b = document.createElement('template'), other = document.implementation.createHTMLDocument('');
        \\const same = a.content === a.content && a.content !== b.content, inert = a.content.ownerDocument === b.content.ownerDocument && a.content.ownerDocument !== document;
        \\const c = document.createElement('template'), d = document.createElement('template'); d.content; other.adoptNode(c); other.adoptNode(d);
        \\const there = c.content.ownerDocument === d.content.ownerDocument && c.content.ownerDocument !== a.content.ownerDocument, back = (document.adoptNode(c), c.content.ownerDocument === a.content.ownerDocument);
        \\return [same, inert, there, back, c.content.ownerDocument.defaultView === null].join(' '); })()
    );
    // Written by a member of the template's, and by the parser; a copy of an empty one has its own.
    try expectText(page, "<b>x</b>|1|0|<i></i>|true|<template><u></u></template>",
        \\(() => { const t = document.createElement('template'); t.innerHTML = '<b>x</b>'; const d = document.createElement('div'); d.innerHTML = '<template><i></i></template><template></template>';
        \\const copy = d.lastChild.cloneNode(true); copy.content.append('own'); const n = document.createElement('template'); n.content.append(document.createElement('u'));
        \\return [t.innerHTML, t.content.childNodes.length, t.childNodes.length, d.firstChild.innerHTML, d.lastChild.content.childNodes.length === 0, n.outerHTML].join('|'); })()
    );
}

test "a template's contents are made when they are first asked for, in the document that is right then" {
    try native_read_page.onPage(contentsWhenAsked);
}

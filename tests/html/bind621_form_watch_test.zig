//! Lane bind621 (GitHub #621): what a form holds - its controls, their names, form.elements - outlives every mutation that
//! cannot change it (dom.form_watch), and none that can.
//!
//! V8 asks a form's named getter before every member read of the form, and the answer needs the form's controls, which one walk
//! of its tree finds. The walk was made again after any change of the page: a class set anywhere, then `form.nodeType`, was
//! 432,000 instructions in a page of 2,000 elements.
//!
//! - the number that says "what the forms hold may be another" (refcount.formsVersion) moves with each mutation that can touch a
//!   control, an image or a form, and with no other;
//! - reads after a mutation of the other kind are answered by the form's own state, as if nothing had happened;
//! - after any of them, in any order, a form is what its controls' owners say it is. A Debug build compares what is kept with a
//!   fresh walk at every read, here and in every other test.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const page =
    \\document.body.insertAdjacentHTML('beforeend', `<div id=other class=a>text<b>bold</b></div>
    \\<form id=f class=k><p id=para>words<i id=italic></i></p><input id=one name=user><input id=two name=email type=text><fieldset id=set><input name=inner></fieldset><img id=pic name=photo></form>
    \\<input id=out form=f name=outside><table><tbody id=rows><tr><td>1</table>`);
    \\for (const id of ['other', 'f', 'para', 'italic', 'one', 'two', 'set', 'pic', 'out', 'rows']) globalThis[id] = document.getElementById(id);
    \\globalThis.controls = f.elements; globalThis.inner = set.elements; globalThis.text = other.firstChild;
    \\globalThis.read = () => f.user === one && f.outside === out && f.none === undefined && f.photo === pic && f.length === 5 && f[4] === out && controls.email === two && controls.length === 5 && inner.length === 1;
    \\read() && read() ? 'ok' : 'another page'
;

/// Changes no form is touched by.
const elsewhere = [_][]const u8{
    "other.className = other.className + 'x'",
    "f.className = 'other'",
    "f.style.color = 'red'",
    "one.setAttribute('value', 'v')",
    "one.placeholder = 'p'",
    "two.disabled = !two.disabled",
    "other.title = 't'",
    "other.setAttribute('name', 'n')",
    "italic.type = 'x'",
    "other.firstChild.data = 'words'",
    "other.textContent = 'words'",
    "other.append(document.createElement('span'), 'text')",
    "other.innerHTML = '<ul><li>1<li>2</ul>'",
    "other.firstChild.remove()",
    "para.append(document.createElement('b'))",
    "other.querySelector('b').remove()",
    "rows.append(rows.firstElementChild.cloneNode(true))",
    "rows.prepend(rows.lastElementChild)",
    "document.body.append(document.querySelector('p'))",
    "one.value = 'typed'",
    "document.createElement('input').name = 'loose'",
    "document.title = 'title'",
    // In a tree that is in no document: every form asked for anything is in one, and so is what a form attribute names.
    "document.createElement('div').append(document.createElement('input'))",
    "document.createElement('div').append(Object.assign(document.createElement('b'), { id: 'f' }))",
    // The form there is asked for nothing: `form.firstChild` asks it for a control of that name first.
    "const loose = document.createElement('div'); loose.innerHTML = '<form id=f><input name=user></form>'; loose.querySelector('input').remove(); loose.textContent = ''",
};

/// Changes that can give a form another control, or a control another name - whether or not they do.
const touching = [_][]const u8{
    "one.name = 'x'; one.name = 'user'",
    "one.id = 'x'; one.id = 'one'",
    "two.removeAttribute('name'); two.name = 'email'",
    "pic.name = 'x'; pic.name = 'photo'",
    "two.type = 'password'; two.type = 'text'",
    "one.setAttribute('form', 'f'); one.removeAttribute('form')",
    // The ID a control's form attribute names.
    "f.id = 'g'; f.id = 'f'",
    "other.id = 'f'; other.id = 'other'",
    "f.append(document.createElement('output')); f.lastChild.remove()",
    "other.innerHTML = '<p><b><button></button></b></p>'",
    "document.body.append(document.createElement('form')); document.body.lastChild.remove()",
    "para.append(Object.assign(document.createElement('img'), { name: 'i' })); para.lastChild.remove()",
    "document.body.append(document.createElement('x-control')); document.body.lastChild.remove()",
    "f.remove(); document.body.append(f)",
    // An element that comes or goes with that ID, in front of the form or behind it.
    "document.body.prepend(Object.assign(document.createElement('div'), { id: 'f' })); document.body.firstChild.remove()",
    "document.body.append(document.createElement('div')); document.body.lastChild.innerHTML = '<p><b id=f></b></p>'; document.body.lastChild.remove()",
    "two.remove(); one.after(two)",
};

fn formsVersion(fixture: *Fixture) !u32 {
    const context = fixture.browser.current_context orelse return error.NoPage;
    return dom.refcount.formsVersion(context.document_instance orelse return error.NoDocument) orelse error.NoCounts;
}

test "the number of what the forms hold moves with a change that can touch one, and with no other" {
    inline for (elsewhere) |change| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        errdefer std.debug.print("change: {s}\n", .{change});
        try fixture.expectOk(page);
        // With a control in the page that names its form by an ID.
        const before = try formsVersion(&fixture);
        try fixture.expectOk("{ " ++ change ++ "; } 'ok'");
        try testing.expectEqual(before, try formsVersion(&fixture));
        try fixture.expectOk("read() ? 'ok' : 'wrong'");
    }
    inline for (touching) |change| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        errdefer std.debug.print("change: {s}\n", .{change});
        try fixture.expectOk(page);
        const before = try formsVersion(&fixture);
        try fixture.expectOk("{ " ++ change ++ "; } 'ok'");
        try testing.expect(before != try formsVersion(&fixture));
        try fixture.expectOk("[...f.elements].every((e) => e.form === f) && f.user === one && f.email === two ? 'ok' : 'wrong'");
    }
}

test "an ID moves the number only where a control of the page names its form by it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk("out.remove(); f.user === one && f.outside === undefined && f.length === 4 ? 'ok' : 'wrong'");
    const before = try formsVersion(&fixture);
    try fixture.expectOk("other.id = 'y'; para.id = 'z'; other.append(Object.assign(document.createElement('b'), { id: 'new' })); f.user === one ? 'ok' : 'wrong'");
    try testing.expectEqual(before, try formsVersion(&fixture));
    try fixture.expectOk("document.body.append(out); f.outside === out ? 'ok' : 'wrong'");
    // The document keeps a bit of each ID that is named, so another ID may be taken for it: few are.
    var taken: usize = 0;
    for (0..10) |i| {
        const last = try formsVersion(&fixture);
        var source: [256]u8 = undefined;
        try fixture.expectOk(try std.fmt.bufPrint(&source, "other.id = 'y{d}'; para.append(Object.assign(document.createElement('b'), {{ id: 'z{d}' }})); f.outside === out ? 'ok' : 'wrong'", .{ i, i }));
        if (last != try formsVersion(&fixture)) taken += 1;
    }
    try testing.expect(taken < 5);
    const again = try formsVersion(&fixture);
    try fixture.expectOk("document.body.prepend(other); other.id = 'f'; f.outside === undefined && out.form === null ? 'ok' : 'wrong'");
    try testing.expect(again != try formsVersion(&fixture));
}

test "a form in no document, and one in a shadow tree, is told of every change of the tree it is in" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\const bad = [], control = (name) => Object.assign(document.createElement('input'), { name });
        \\const holds = (form, length, when) => { for (let i = 0; i < 3; i++) if (form.length !== length || form.elements.length !== length || form.none !== undefined) { bad.push(when + ': ' + form.length); break; } };
        \\const loose = document.createElement('div'); loose.innerHTML = '<p></p><form><input name=a></form>';
        \\const g = loose.lastChild;
        \\holds(g, 1, 'in no document');
        \\g.append(control('b')); holds(g, 2, 'a control there'); if (g.b !== g.lastChild) bad.push('its name');
        \\g.firstChild.remove(); holds(g, 1, 'one that went'); if (g.a !== undefined) bad.push('the name that went');
        \\// A shadow tree goes out of the document, and comes back, with its host: none of its own nodes is linked or unlinked.
        \\const host = document.body.appendChild(document.createElement('div')), shadow = host.attachShadow({ mode: 'open' });
        \\shadow.innerHTML = '<form id=s><input name=a></form><input name=out form=s>';
        \\const s = shadow.firstChild, out = shadow.lastChild;
        \\holds(s, 2, 'in a shadow tree'); if (s.out !== out) bad.push('the one that names it');
        \\s.append(control('b')); holds(s, 3, 'a control there');
        \\host.remove(); holds(s, 2, 'the host went'); if (out.form !== null) bad.push('a form attribute in no document');
        \\s.append(control('c')); holds(s, 3, 'a control in no document');
        \\document.body.append(host); holds(s, 4, 'the host came back'); if (s.out !== out || out.form !== s) bad.push('and the form attribute');
        \\const above = document.createElement('section'); host.before(above); above.append(host); holds(s, 4, 'below another element');
        \\above.remove(); holds(s, 3, 'with what is above it'); s.lastChild.remove(); holds(s, 2, 'and one went');
        \\document.body.prepend(above); holds(s, 3, 'and came back so');
        \\bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
}

test "a document no form of which was asked for anything looks at no change" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("document.body.innerHTML = '<form id=f><input name=a></form><p id=p></p>'; 'ok'");
    const before = try formsVersion(&fixture);
    // `form.append` would ask the form for a control of that name: the member is called on it instead.
    try fixture.expectOk("const form = document.getElementById('f'), input = document.querySelector('input'); for (let i = 0; i < 20; i++) { input.name = 'n' + i; input.remove(); Element.prototype.append.call(form, input); } 'ok'");
    try testing.expectEqual(before, try formsVersion(&fixture));
    try fixture.expectOk("form.n19 === input && form.n18 === undefined ? 'ok' : 'wrong'");
}

/// A change that touches no form, then one read: each read is the form's own answer.
const reads_after_a_change = [_]struct { []const u8, i64, i64 }{
    // What it reads; the reads answered with a value, and with "no such name".
    .{ "if (f.user === one) k++;", 1, 0 },
    .{ "if (f.photo === pic) k++;", 1, 0 },
    .{ "if (f.outside === out) k++;", 1, 0 },
    .{ "if (f.none === undefined) k++;", 0, 1 },
    .{ "if (f.requestSubmit === HTMLFormElement.prototype.requestSubmit) k++;", 0, 1 },
    .{ "if (f[4] === out) k++;", 1, 0 },
    .{ "if (controls.email === two) k++;", 1, 0 },
    .{ "if (controls[1] === two) k++;", 1, 0 },
    .{ "if (controls.length === 5) k++;", 1, 0 },
    .{ "if (inner.length === 1) k++;", 1, 0 },
};

test "a form's names and controls are read from its own state after every change that touches no form" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    inline for (reads_after_a_change) |read| {
        const direct = try fixture.counter("direct_member_calls");
        const missed = try fixture.counter("direct_named_misses");
        errdefer std.debug.print("read: {s}\n", .{read[0]});
        // By a member that is not direct, or the count below would hold the write too.
        try fixture.expectOk(comptime loopOf("text.replaceData(0, 9, String(i)); " ++ read[0]));
        try testing.expectEqual(100 * read[1], try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(100 * read[2], try fixture.counter("direct_named_misses") - missed);
    }
}

/// A form, by its controls' own word: `e.form` is worked out at every read and keeps nothing (html.form_associated.formOwner).
/// The past names map (HTML 4.10.3) is kept beside it: a name read while one element has it stands for the element until its
/// owner changes.
const model =
    \\globalThis.listed = 'button,fieldset,input,object,output,select,textarea';
    \\globalThis.past = new Map();
    \\globalThis.pastOf = (form) => past.get(form) ?? past.set(form, new Map()).get(form);
    \\globalThis.controlsOf = (form) => [...form.getRootNode().querySelectorAll(listed)].filter((e) => e.form === form && !(e.localName === 'input' && e.type === 'image'));
    \\globalThis.imagesOf = (form) => [...form.getRootNode().querySelectorAll('img')].filter((e) => e.closest('form') === form);
    \\globalThis.named = (list, name) => list.filter((e) => name !== '' && (e.id === name || e.getAttribute('name') === name));
    \\globalThis.forget = () => { for (const [form, names] of past) for (const [name, e] of names) if ((e.localName === 'img' ? e.closest('form') : e.form) !== form) names.delete(name); };
    \\// HTML 4.10.18.3 "reset the form owner", for what is taken out with `e`: alone with what is below `e`, in no document, an
    \\// element's owner is its nearest form; and one that stays loses a form that goes.
    \\globalThis.leaves = (e) => { for (const [form, names] of past) for (const [name, kept] of names) if (e.contains(kept) ? !e.contains(form) || kept.closest('form') !== form : e.contains(form)) names.delete(name); };
    \\globalThis.same = (value, want) => Array.isArray(want) ? value instanceof RadioNodeList && value.length === want.length && want.every((e, i) => value[i] === e) : value === want;
    \\// A control of the name 'length' hides the form's own.
    \\globalThis.lengthOf = (form) => Reflect.get(HTMLFormElement.prototype, 'length', form);
    \\globalThis.formCheck = (form, names, when) => {
    \\  const controls = controlsOf(form), images = imagesOf(form), elements = form.elements;
    \\  if (elements.length !== controls.length || lengthOf(form) !== controls.length) return when + ': length ' + elements.length + ' and ' + lengthOf(form) + ', not ' + controls.length;
    \\  for (let i = 0; i <= controls.length; i++) if (elements[i] !== controls[i] || form[i] !== controls[i]) return when + ': at ' + i;
    \\  for (const name of names) {
    \\    const found = named(controls, name), candidates = found.length ? found : named(images, name);
    \\    const want = candidates.length > 1 ? candidates : candidates[0] ?? pastOf(form).get(name) ?? Reflect.get(HTMLFormElement.prototype, name, form);
    \\    if (!same(form[name], want)) return when + ': form[' + name + '] is ' + String(form[name]) + ', not ' + String(want);
    \\    if (candidates.length === 1) pastOf(form).set(name, candidates[0]);
    \\    if (!same(form[name], want)) return when + ': form[' + name + '] a second time';
    \\    // WebIDL 3.9.7: a member of the collection's prototype chain hides a control's name.
    \\    if (!same(elements[name], name in HTMLFormControlsCollection.prototype ? Reflect.get(HTMLFormControlsCollection.prototype, name, elements) : found.length > 1 ? found : found[0])) return when + ': elements[' + name + ']';
    \\  }
    \\  return 'ok';
    \\};
    \\'ok'
;

test "a form is what its controls' owners say after every change of the page, in any order" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(model);
    try fixture.expectOk(
        \\(() => {
        \\  let seed = 5;
        \\  const random = (n) => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % n;
        \\  const names = ['a', 'b', 'c', 'f0', 'f1', 'f2', 'none', 'id', 'length', 'submit', ''];
        \\  const box = document.body.appendChild(document.createElement('div'));
        \\  const forms = [0, 1, 2].map((i) => Object.assign(document.createElement('form'), { id: 'f' + i }));
        \\  box.append(document.createElement('p'), forms[0], document.createElement('div'), forms[1]);
        \\  // The third form is in a tree of its own.
        \\  const loose = document.createElement('section'); loose.append(forms[2]);
        \\  const tags = ['input', 'button', 'select', 'textarea', 'output', 'fieldset', 'object', 'img', 'span', 'p', 'label'];
        \\  const all = () => [...box.querySelectorAll('*'), ...loose.querySelectorAll('*')].filter((e) => !forms.includes(e));
        \\  const places = () => [box, loose, ...forms, ...all().filter((e) => ['p', 'div', 'section', 'fieldset', 'span', 'label'].includes(e.localName))];
        \\  for (let step = 0; step < 3000; step++) {
        \\    const nodes = all(), node = nodes[random(nodes.length || 1)], name = names[random(names.length)], place = places()[random(places().length)];
        \\    switch (random(15)) {
        \\      case 0: case 1: case 2: { const e = document.createElement(tags[random(tags.length)]); if (random(2)) e.setAttribute('name', name); if (!random(3)) e.id = name; if (!random(5)) e.setAttribute('form', 'f' + random(3)); place.append(e); break; }
        \\      case 3: node?.setAttribute('name', name); break;
        \\      case 4: if (node) node.id = name; break;
        \\      case 5: node?.removeAttribute(['name', 'id', 'form'][random(3)]); break;
        \\      case 6: node?.setAttribute('form', 'f' + random(4)); break;
        \\      case 7: if (node) node.setAttribute('type', ['image', 'text', 'button'][random(3)]); break;
        \\      case 8: if (node && !forms.some((f) => node.contains(f))) { leaves(node); node.remove(); } break;
        \\      case 9: if (node && !node.contains(place)) { leaves(node); place.prepend(node); } break;
        \\      case 10: { const form = forms[random(3)], id = 'f' + random(3); form.id = id; break; }
        \\      case 11: { const form = forms[random(3)]; if (!form.contains(place) && !place.closest('form')) { leaves(form); place.append(form); } break; }
        \\      case 12: place.append('text'); if (node) node.className = 'c' + step; break;
        \\      case 13: { const holder = document.createElement('div'); holder.innerHTML = '<p><b><input name=a></b></p><i id=b></i>'; place.append(holder); break; }
        \\      case 14: if (nodes.length > 40) for (const e of nodes.slice(20)) if (e.isConnected && !forms.some((f) => e.contains(f))) { leaves(e); e.remove(); } break;
        \\    }
        \\    forget();
        \\    const told = formCheck(forms[random(3)], [names[random(names.length)], name, names[random(names.length)]], 'step ' + step);
        \\    if (told !== 'ok') return told;
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "a property script gave a form hides a control's name, and a framework's own properties hide nothing" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\{
        \\const bad = [];
        \\// As React marks its elements: enumerable properties, one of a name no source has.
        \\const key = '__props$' + Math.random().toString(36).slice(2);
        \\f[key] = { a: 1 }; Object.defineProperty(f, '__fiber', { value: 7, configurable: true, writable: true });
        \\for (let i = 0; i < 5; i++) {
        \\  if (f[key].a !== 1 || f.__fiber !== 7) bad.push('a property of its own');
        \\  if (f.user !== one || f.none !== undefined || f.nodeType !== 1) bad.push('a name');
        \\}
        \\// Before a control has the name: the property goes on hiding it, and the name is never read as the control's.
        \\f.late = 'own';
        \\one.name = 'late';
        \\for (let i = 0; i < 5; i++) if (f.late !== 'own') bad.push('hidden');
        \\one.name = 'user';
        \\delete f.late;
        \\if (f.late !== undefined) bad.push('a past name that was never read');
        \\one.name = 'late';
        \\for (let i = 0; i < 5; i++) if (f.late !== one) bad.push('the control once it is gone');
        \\// Read, it is a past name.
        \\one.name = 'user';
        \\for (let i = 0; i < 5; i++) if (f.late !== one || f.user !== one) bad.push('a past name');
        \\// WebIDL 3.9.3: a name the form has takes no value of script's.
        \\f.user = 5;
        \\let refused = false; try { (() => { 'use strict'; f.user = 5; })(); } catch (error) { refused = error instanceof TypeError; }
        \\if (f.user !== one || !refused || Object.hasOwn(f, 'user') !== true) bad.push('a write over a name');
        \\bad.length === 0 ? 'ok' : [...new Set(bad)].join('; ');
        \\}
    );
}

test "a custom element that becomes a control is one of its form from then on" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\{
        \\const late = document.createElement('x-late'); late.setAttribute('name', 'late'); f.append(late);
        \\const before = f.late === undefined && f.length === 5 && f.late === undefined;
        \\customElements.define('x-late', class extends HTMLElement { static formAssociated = true; constructor() { super(); this.attachInternals(); } });
        \\before && f.late === late && f.length === 6 && f.elements.late === late && [...f.elements].includes(late) ? 'ok' : 'wrong';
        \\}
    );
}

test "a control the parser gives a form that is none of its ancestors is the form's from then on, until it moves" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // HTML 13.2.6.1 "create an element for a token" step 15: the form element pointer. A live parser and an inert one.
    try fixture.expectOk(
        \\{
        \\const bad = [], frame = document.body.appendChild(document.createElement('iframe')), d = frame.contentDocument;
        \\d.open();
        \\d.write('<!doctype html><div><form id=p><input name=first></div>');
        \\const p = d.getElementById('p');
        \\for (let i = 0; i < 3; i++) if (p.late !== undefined || p.length !== 1 || p.first !== p[0]) bad.push('before');
        \\d.write('<input name=late><table><tr><td><input name=cell></table>');
        \\const late = d.querySelector('[name=late]'), cell = d.querySelector('[name=cell]');
        \\for (let i = 0; i < 3; i++) if (late.form !== p || p.late !== late || p.cell !== cell || p.length !== 3 || p.elements.late !== late) bad.push('after');
        \\d.write('</form>'); d.close();
        \\if (p.late !== late || p.length !== 3) bad.push('closed');
        \\d.body.append(late);
        \\for (let i = 0; i < 3; i++) if (late.form !== null || p.late !== undefined || p.length !== 2) bad.push('moved');
        \\p.append(late);
        \\if (p.late !== late || p.length !== 3) bad.push('back');
        \\const inert = new DOMParser().parseFromString('<div><form id=q></div><input name=late><img name=pic>', 'text/html');
        \\const q = inert.getElementById('q'), other = inert.querySelector('input');
        \\for (let i = 0; i < 3; i++) if (other.form !== q || q.late !== other || q.length !== 1) bad.push('inert');
        \\bad.length === 0 ? 'ok' : [...new Set(bad)].join('; ');
        \\}
    );
}

test "a form and its controls stay together, or part, in another document" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\{
        \\const bad = [], there = document.implementation.createHTMLDocument('');
        \\const whole = (form, length, when) => { for (let i = 0; i < 3; i++) if (form.length !== length || [...form.elements].some((e) => e.form !== form) || form.user !== one || form.none !== undefined) bad.push(when); };
        \\whole(f, 5, 'here');
        \\// A control goes: into a document that has read no form, and one that has.
        \\there.adoptNode(two);
        \\for (let i = 0; i < 3; i++) if (f.email !== undefined || f.length !== 4) bad.push('one adopted');
        \\f.append(two); whole(f, 5, 'and back');
        \\// The form goes, with all of them but the one that names it by its ID.
        \\there.body.append(f); whole(f, 4, 'there');
        \\if (out.form !== null || f.outside !== undefined) bad.push('the one that stayed');
        \\there.body.append(out); whole(f, 5, 'both there');
        \\one.name = 'other'; if (f.other !== one || f.user !== one) bad.push('a name changed there');
        \\one.name = 'user';
        \\const other = there.createElement('div'); there.body.append(other); other.className = 'x'; whole(f, 5, 'after a change there');
        \\document.adoptNode(f); whole(f, 4, 'a tree of its own here');
        \\other.id = 'y'; one.type = 'image'; if (f.length !== 3 || [...f.elements].includes(one)) bad.push('an image button is none');
        \\one.type = 'text'; whole(f, 4, 'and is one again');
        \\bad.length === 0 ? 'ok' : [...new Set(bad)].join('; ');
        \\}
    );
}

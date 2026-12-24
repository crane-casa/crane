//! ins653 (GitHub #963): a change of an attribute that an element's type has steps for is the direct path's too where those steps are the
//! element's own affair (dom.attribute_change_steps TypeSteps.quiet): an input's `type` while nobody has written to it, its `checked` and its
//! `name`, an option's `selected` while no select has it, a button's `commandfor`. Everything a page builds a form with went the generic way:
//! `input.type = 'checkbox'` took 3,300 instructions, more than the input.
//!
//! The first test counts that the direct path makes the change, once a write; the second that it does not where the steps do more, and that
//! they were run. The others compare: the same change made by an Attr node, which is the generic call's always, leaves the same element,
//! whatever it was before - every type into every other, beside a value, a check, a file, a source - and tells the same to its form, its
//! radio button group, an observer, a style sheet and a customized built-in element's class.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const loopOf = bind621_page.loopOf;

/// Each with one write of an attribute.
const direct = [_][]const u8{
    "const e = doc.createElement('input'); e.type = 'checkbox'; if (e.type === 'checkbox' && e.value === 'on') k++;",
    "const e = doc.createElement('input'); e.type = 'nonsense ' + i; if (e.type === 'text' && e.getAttribute('type') === 'nonsense ' + i) k++;",
    "const e = doc.createElement('input'); e.setAttribute('type', 'radio'); if (e.type === 'radio' && !e.checked) k++;",
    "const e = doc.createElement('input'); e.type = 'image'; if (e.type === 'image') k++;",
    "const e = doc.createElement('input'); e.name = 'n' + i; if (e.name === 'n' + i && e.outerHTML === '<input name=\"n' + i + '\">') k++;",
    "const e = doc.createElement('input'); e.defaultChecked = true; if (e.checked && e.getAttribute('checked') === '') k++;",
    "const e = doc.createElement('input'); e.setAttribute('checked', ''); if (e.checked && e.defaultChecked) k++;",
    "const e = doc.createElement('input'); e.checked = true; e.name = 'x'; if (e.checked && e.name === 'x') k++;",
    "const e = doc.createElement('input'); e.multiple = true; if (e.multiple) k++;",
    "const e = doc.createElement('option'); e.defaultSelected = true; if (e.selected) k++;",
    "const e = doc.createElement('option'); e.disabled = true; if (e.disabled && !e.selected) k++;",
    "const e = doc.createElement('button'); e.setAttribute('commandfor', 'b' + i); if (e.commandForElement === null) k++;",
    "const e = doc.createElement('script'); e.setAttribute('async', ''); if (e.async) k++;",
    "const e = doc.createElement('script'); e.type = 'module'; if (e.type === 'module') k++;",
    "const e = doc.createElement('script'); e.defer = true; if (e.defer && e.async) k++;",
    "const e = doc.createElement('link'); e.rel = 'stylesheet'; if (e.relList.contains('stylesheet') && e.sheet === null) k++;",
    "const e = doc.createElement('link'); e.setAttribute('href', 'x' + i); if (e.getAttribute('href') === 'x' + i) k++;",
    "const e = doc.createElement('link'); e.setAttribute('as', 'style'); if (e.as === 'style') k++;",
    "const e = doc.createElement('link'); e.disabled = true; if (e.disabled) k++;",
};

/// Each with one write that is the generic call's: the steps set another attribute, let go of an object, look for an image, or are a select's; or
/// Trusted Types has data for the attribute (ins653_trusted_writes_test), which says nothing of the steps.
const generic = [_][]const u8{
    "const e = doc.createElement('script'); e.setAttribute('src', 'x' + i + '.js'); if (e.async && e.getAttribute('src') === 'x' + i + '.js') k++;",
    "const e = doc.createElement('input'); e.value = 'mine'; e.type = 'hidden'; if (e.getAttribute('value') === 'mine' && e.value === 'mine') k++;",
    "const e = doc.createElement('input'); e.checked = true; e.type = 'checkbox'; if (e.checked && e.type === 'checkbox') k++;",
    "sourced.type = i & 1 ? 'image' : 'text'; if (sourced.type === (i & 1 ? 'image' : 'text')) k++;",
    "const e = select.options[1]; e.toggleAttribute('selected', !(i & 1)); if (e.defaultSelected === !(i & 1)) k++;",
};

test "what an input, an option or a button has of its own to do for an attribute is done by the direct path" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.select = doc.createElement('select'); select.innerHTML = '<option>a<option>b'; globalThis.sourced = doc.createElement('input'); sourced.src = 'x.png'; 'ok'");
    var failed = false;
    inline for (.{ direct, generic }, .{ 100, 0 }) |statements, wanted| inline for (statements) |statement| {
        // Its check is a direct write too, and no attribute's.
        const before = try fixture.counter("direct_writes");
        const others: i64 = @intCast(std.mem.count(u8, statement, "e.checked = "));
        try fixture.expectOk(comptime loopOf(statement));
        const made = try fixture.counter("direct_writes") - before - 100 * others;
        if (made != wanted) {
            std.debug.print("{d} direct writes for {d}: {s}\n", .{ made, wanted, statement });
            failed = true;
        }
    };
    try testing.expect(!failed);
}

const both_ways =
    \\const types = ['text', 'hidden', 'checkbox', 'radio', 'file', 'image', 'color', 'date', 'month', 'number', 'range', 'submit', 'reset', 'button', 'email', 'search', 'password', 'url', 'tel', 'time', 'week', 'datetime-local', 'RADIO', 'nonsense', '', null];
    \\// The change by the member, and by an Attr node, which is the generic call's.
    \\const ways = {
    \\  member: (e, name, value) => { if (value === null) e.removeAttribute(name); else if (name === 'type') e.type = value; else e.setAttribute(name, value); },
    \\  node: (e, name, value) => { const had = e.getAttributeNode(name); if (value === null) { if (had) e.removeAttributeNode(had); return; } const a = doc.createAttribute(name); a.value = value; e.setAttributeNode(a); },
    \\};
    \\const before = {
    \\  nothing: () => {},
    \\  'a value attribute': (e) => { e.setAttribute('value', ' 2026-12-24 \n'); },
    \\  'a value of its own': (e) => { try { e.value = '7'; } catch { /* a file input's is what a person chose */ } },
    \\  'a check': (e) => { e.checked = true; },
    \\  'the check attribute': (e) => { e.setAttribute('checked', ''); e.name = 'n'; },
    \\  'a source': (e) => { e.setAttribute('src', 'data:,'); },
    \\  'limits': (e) => { e.min = '3'; e.max = '9'; e.step = '2'; e.multiple = true; e.setAttribute('value', 'a@b, c@d'); },
    \\  'a message': (e) => { e.setCustomValidity('no'); e.setCustomValidity(''); },
    \\};
    \\const read = (f) => { try { const v = f(); return v === null || typeof v !== 'object' ? String(v) : v.constructor.name + ' ' + (v.length ?? ''); } catch (e) { return e.name; } };
    \\const say = (e) => [() => e.type, () => e.value, () => e.defaultValue, () => e.checked, () => e.defaultChecked, () => e.indeterminate, () => e.files, () => e.valueAsNumber, () => e.selectionStart, () => e.willValidate,
    \\  () => e.validity.valid + e.validationMessage, () => e.matches(':checked') + ' ' + e.matches(':default') + ' ' + e.matches(':read-write') + ' ' + e.matches(':in-range') + ' ' + e.matches(':placeholder-shown'),
    \\  () => e.outerHTML, () => e.cloneNode().value + e.cloneNode().checked, () => { const f = doc.createElement('form'); f.append(e); e.name ||= 'x'; return JSON.stringify([...new FormData(f)].map((p) => [p[0], String(p[1])])); }].map(read).join(' | ');
    \\globalThis.compareTypes = (from) => {
    \\  let asked = 0;
    \\  for (const how in before) for (const to of types) {
    \\    const said = [];
    \\    for (const way in ways) { const e = doc.createElement('input'); if (from !== null) e.setAttribute('type', from); before[how](e); ways[way](e, 'type', to); said.push(say(e)); }
    \\    if (said[0] !== said[1]) return from + ' into ' + to + ' with ' + how + ': ' + said.join('  BUT  ');
    \\    asked++;
    \\  }
    \\  return asked === 208 ? 'ok' : 'asked ' + asked;
    \\};
    \\'ok'
;

test "an input whose type is set directly is the input that the generic call makes of it, whatever it was" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("(() => { " ++ both_ways[0 .. both_ways.len - "'ok'".len] ++ "return 'ok'; })()");
    for ([_][]const u8{ "null", "'hidden'", "'checkbox'", "'radio'", "'file'", "'image'", "'range'", "'email'", "'submit'", "'date'" }) |from| {
        const source = try std.fmt.allocPrint(testing.allocator, "compareTypes({s})", .{from});
        defer testing.allocator.free(source);
        try fixture.expectOk(source);
    }
}

/// The same steps in two documents alike, one by the members and one by Attr nodes, and what each says after each step.
const whoever_hears =
    \\(() => {
    \\  const build = () => {
    \\    const d = doc.implementation.createHTMLDocument(''), log = [];
    \\    d.body.innerHTML = '<style>input:checked { color: red } [type=radio] { width: 7px }</style><form id="f"><input id="a" type="radio" name="g" checked><input id="b" type="radio" name="h" checked><input id="c"><p><input id="e" type="checkbox"></p></form><form id="o"><input id="z" type="radio" name="g" checked></form><select id="s"><option id="p">one</option><option id="q" selected>two</option></select>';
    \\    const at = (id) => d.getElementById(id);
    \\    const watch = new MutationObserver(() => {}); watch.observe(d.body, { attributes: true, attributeOldValue: true, subtree: true });
    \\    return { d, at, log, say: () => {
    \\      const records = watch.takeRecords().map((r) => [r.target.id, r.attributeName, r.oldValue, r.target.getAttribute(r.attributeName)].join(':'));
    \\      return JSON.stringify([records, [...d.querySelectorAll('input')].map((e) => [e.id, e.type, e.checked, e.name, e.value, e.form && e.form.id, e.matches(':checked'), e.matches(':indeterminate')].join()), [...at('s').options].map((o) => [o.id, o.selected, o.disabled].join()),
    \\        at('s').selectedIndex, [...at('f').elements].length, String([...new FormData(at('f'))]), Object.keys(at('f').elements).length, at('f').elements.g && at('f').elements.g.length, d.querySelectorAll('input:checked').length]);
    \\    } };
    \\  };
    \\  const set = { member: (e, name, value) => { if (value === null) e.removeAttribute(name); else if (name === 'type') e.type = value; else if (name === 'name') e.name = value; else e.setAttribute(name, value); },
    \\    node: (e, name, value) => { const had = e.getAttributeNode(name); if (value === null) { if (had) e.removeAttributeNode(had); return; } const a = e.ownerDocument.createAttribute(name); a.value = value; e.setAttributeNode(a); } };
    \\  const steps = [
    \\    ['b', 'name', 'g'], ['a', 'checked', null], ['c', 'type', 'radio'], ['c', 'name', 'g'], ['c', 'checked', ''], ['z', 'name', 'other'], ['a', 'name', 'other'], ['e', 'checked', ''], ['e', 'type', 'radio'], ['e', 'name', 'g'],
    \\    ['z', 'form', 'f'], ['z', 'name', 'g'], ['z', 'form', null], ['p', 'selected', ''], ['q', 'selected', null], ['q', 'disabled', ''], ['p', 'disabled', ''], ['p', 'selected', null], ['c', 'type', null], ['c', 'type', 'checkbox'], ['c', 'checked', null], ['c', 'checked', ''],
    \\  ];
    \\  const [one, two] = [build(), build()];
    \\  if (one.say() !== two.say()) return 'not alike at the start';
    \\  for (const [id, name, value] of steps) {
    \\    set.member(one.at(id), name, value); set.node(two.at(id), name, value);
    \\    const said = [one.say(), two.say()];
    \\    if (said[0] !== said[1]) return [id, name, value].join() + ': ' + said.join('  BUT  ');
    \\  }
    \\  return 'ok';
    \\})()
;

test "a form, a radio button group, a select and an observer hear of it as they do of the generic call" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(whoever_hears);
}

const by_its_class =
    \\(() => {
    \\  const log = [];
    \\  class Made extends HTMLInputElement {
    \\    static observedAttributes = ['type', 'name', 'checked'];
    \\    attributeChangedCallback(name, old, now) { log.push([name, old, now, this.type, this.checked, this.value].join()); if (name === 'type' && now === 'radio') { this.type = 'checkbox'; this.setAttribute('name', 'inner'); } }
    \\  }
    \\  customElements.define('made-input-' + (globalThis.made = (globalThis.made ?? 0) + 1), Made, { extends: 'input' });
    \\  const of = (way) => { log.length = 0; const e = document.createElement('input', { is: 'made-input-' + made }); way(e, 'type', 'hidden'); way(e, 'type', 'radio'); way(e, 'checked', ''); way(e, 'name', 'x'); log.push(e.outerHTML, e.checked); return log.join(' | '); };
    \\  const said = [of((e, name, value) => { if (name === 'type') e.type = value; else e.setAttribute(name, value); }), of((e, name, value) => { const a = document.createAttribute(name); a.value = value; e.setAttributeNode(a); })];
    \\  if (said[0].split('checkbox').length < 3) return 'the class was not told: ' + said[0];
    \\  return said[0] === said[1] ? 'ok' : said.join('  BUT  ');
    \\})()
;

test "a customized built-in element's class is told after the element's own steps" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(by_its_class);
}

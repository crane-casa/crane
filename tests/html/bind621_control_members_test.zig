//! Lane bind621 (GitHub #621): what a page reads of a form's controls - `select.value`, `option.selected`, `textarea.value`,
//! `button.type`, a control's `form` - is answered from the control by the binding itself (bind621_state_members_test.zig has an input's
//! own).
//!
//! `select.value` was 5,200 instructions of a select with one option: a list of the options was made for the read, and each option's bits
//! were looked up in a table of the Browser's by its address.
//!
//! - each read is answered once, outside the DOM-algorithm bracket;
//! - the answers are HTML's after every change of the options, of the selection and of the owner: rules in the page's own script,
//!   checked in Chrome 160 too.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\document.body.insertAdjacentHTML('beforeend', `<form id=owner><select id=one><option value=a>A<option selected>  B b <optgroup><option value=c label=see>C</optgroup></select>
    \\<select id=many multiple size=4><option>1<option selected>2</select><select id=none></select><textarea id=lines>typed</textarea><button id=push>x</button><fieldset id=set></fieldset><output id=out></output><object id=thing></object></form>
    \\<input id=away form=owner><button id=still type=button></button><option id=free value=f>free</option>`);
    \\for (const id of ['owner', 'one', 'many', 'none', 'lines', 'push', 'set', 'out', 'thing', 'away', 'still']) globalThis[id] = document.getElementById(id);
    \\globalThis.free = document.createElement('option'); free.value = 'f'; free.append('free'); globalThis.second = one.options[1]; globalThis.third = one.options[2];
    \\globalThis.held2 = [...one.options, ...many.options]; lines.value === 'typed' ? 'ok' : 'no text'
;

const reads = [_][]const u8{
    "if (one.value === 'B b') k++;",
    "if (one.selectedIndex === 1) k++;",
    "if (one.length === 3) k++;",
    "if (one.type === 'select-one') k++;",
    "if (one.form === owner) k++;",
    "if (one.item(2) === third) k++;",
    "if (one.item(3) === null) k++;",
    "if (many.type === 'select-multiple') k++;",
    "if (many.value === '2') k++;",
    "if (many.selectedIndex === 1) k++;",
    "if (none.value === '') k++;",
    "if (none.selectedIndex === -1) k++;",
    "if (second.selected) k++;",
    "if (!third.selected) k++;",
    "if (second.value === 'B b') k++;",
    "if (third.value === 'c') k++;",
    "if (second.text === 'B b') k++;",
    "if (second.label === 'B b') k++;",
    "if (third.label === 'see') k++;",
    "if (third.index === 2) k++;",
    "if (second.form === owner) k++;",
    "if (free.form === null) k++;",
    "if (free.index === 0) k++;",
    "if (lines.value === 'typed') k++;",
    "if (lines.type === 'textarea') k++;",
    "if (lines.form === owner) k++;",
    "if (push.type === 'submit') k++;",
    "if (still.type === 'button') k++;",
    "if (push.form === owner) k++;",
    "if (still.form === null) k++;",
    "if (set.form === owner) k++;",
    "if (out.form === owner) k++;",
    "if (thing.form === owner) k++;",
    "if (away.form === owner) k++;",
};

test "each read of a select's, an option's, a textarea's and a button's own state is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (reads) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

test "a select's value, index, length and items follow its options and what is selected" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], options = (s) => [...s.querySelectorAll('option')].filter((o) => o.parentNode === s || (o.parentNode.localName === 'optgroup' && o.parentNode.parentNode === s) );
        \\  const check = (what, s) => {
        \\    const list = options(s), at = list.findIndex((o) => o.selected), chosen = list[at];
        \\    if (s.length !== list.length || s.options.length !== list.length) bad.push(what + ': length ' + s.length);
        \\    if (s.selectedIndex !== at) bad.push(what + ': selectedIndex ' + s.selectedIndex + ', not ' + at);
        \\    if (s.value !== (chosen ? chosen.value : '')) bad.push(what + ': value ' + s.value);
        \\    list.forEach((o, i) => { if (s.item(i) !== o || s[i] !== o || o.index !== i) bad.push(what + ': item ' + i); });
        \\    if (s.item(list.length) !== null || (!s.multiple && list.filter((o) => o.selected).length > 1)) bad.push(what + ': one past the last, or two selected');
        \\  };
        \\  check('parsed', one); check('several', many); check('empty', none);
        \\  one.value = 'c'; check('value set', one); if (one.value !== 'c') bad.push("'c' is not selected"); one.value = 'no such'; check('no such value', one); if (one.selectedIndex !== -1) bad.push('something is selected');
        \\  one.selectedIndex = 0; check('index set', one); one.options[1].selected = true; check('an option selected', one); if (one.selectedIndex !== 1) bad.push('not the second');
        \\  one.options[1].selected = false; check('and not', one); one.options[2].disabled = true; one.selectedIndex = 2; check('a disabled one', one);
        \\  one.append(new Option('last', 'z', true, true)); check('one more, selected', one); if (one.value !== 'z') bad.push("'z' is not selected");
        \\  one.lastChild.remove(); check('and gone', one); one.prepend(new Option('first', 'q')); check('one before', one); one.length = 2; check('cut to two', one); one.length = 5; check('grown to five', one);
        \\  one.replaceChildren(); check('none left', one); one.add(new Option('x')); check('one added', one); one.remove(0); check('and removed', one);
        \\  many.options[0].selected = true; check('two of several', many); if (many.value !== '1' || many.selectedIndex !== 0) bad.push('the first of two'); many.selectedIndex = 1; check('one of several', many); many.multiple = false; check('no longer several', many);
        \\  // Of nested groups and other elements in between, an option counts where the select has it.
        \\  none.innerHTML = '<optgroup><option>i</option></optgroup><hr><option selected>j</option>'; check('groups', none); if (none.value !== 'j') bad.push("'j' is not selected");
        \\  owner.reset(); check('reset', one); check('reset, several', many); check('reset, groups', none);
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 5).join('; ');
        \\})()
    );
}

test "an option's value, text and label are its attributes' or its text's, stripped and collapsed" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], says = (what, o, text, value = text, label = text) => { for (let i = 0; i < 2; i++) if (o.text !== text || o.value !== value || o.label !== label) bad.push(what + ': ' + JSON.stringify([o.text, o.value, o.label])); };
        \\  const o = document.createElement('option'); says('empty', o, '');
        \\  for (const [text, stripped] of [['a', 'a'], ['  a \n b\t', 'a b'], [' ', ''], ['\u00a0x\u00a0', '\u00a0x\u00a0'], ['\u00e9  \u{1f600}', '\u00e9 \u{1f600}'], ['w '.repeat(2000), 'w '.repeat(1999) + 'w']]) { o.textContent = text; says(JSON.stringify(text.slice(0, 12)), o, stripped); }
        \\  o.textContent = 'a'; o.setAttribute('value', ' v  v '); says('a value', o, 'a', ' v  v '); o.setAttribute('label', 'l'); says('a label', o, 'a', ' v  v ', 'l'); o.setAttribute('label', ''); if (o.label !== 'a' && o.label !== '') bad.push('an empty label: ' + o.label);
        \\  o.removeAttribute('label'); o.removeAttribute('value'); o.append(document.createElement('b'), ' c'); o.querySelector('b').textContent = ' in b '; says('nested', o, 'a in b c');
        \\  const script = document.createElement('script'); script.textContent = 'not this'; o.append(script); says('a script in it', o, 'a in b c'); o.append(document.createComment('nor this')); says('a comment', o, 'a in b c');
        \\  // An option outside a select keeps its own state.
        \\  const free = document.createElement('option'); if (free.selected || free.index !== 0) bad.push('a free one'); free.selected = true; if (!free.selected) bad.push('a free one selected'); free.setAttribute('selected', ''); free.selected = false; if (free.selected || !free.defaultSelected) bad.push('its attribute');
        \\  const copy = free.cloneNode(); if (!copy.defaultSelected) bad.push('a copy');
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 5).join('; ');
        \\})()
    );
}

test "a control's form is the one its form attribute names, or its nearest one" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], kinds = ['button', 'fieldset', 'input', 'object', 'output', 'select', 'textarea'], other = document.createElement('form'); other.id = 'other'; document.body.append(other);
        \\  for (const kind of kinds) {
        \\    const e = document.createElement(kind), is = (what, want) => { for (let i = 0; i < 2; i++) if (e.form !== want) bad.push(kind + ', ' + what); };
        \\    is('loose', null); owner.append(e); is('in a form', owner); const p = document.createElement('p'); owner.append(p); p.append(e); is('deeper', owner);
        \\    e.setAttribute('form', 'other'); is('by its attribute', other); e.setAttribute('form', 'nothing'); is('of no such form', null); e.removeAttribute('form'); is('without it', owner);
        \\    document.body.append(e); is('outside', null); e.setAttribute('form', 'owner'); is('from outside', owner); e.remove(); is('taken out', null);
        \\    e.removeAttribute('form'); p.append(e); p.remove(); is('its paragraph taken out', null); p.remove();
        \\  }
        \\  // A tree with a form that is in no document.
        \\  const f = document.createElement('form'), i = document.createElement('input'); f.append(i); if (i.form !== f) bad.push('a loose form'); i.remove(); if (i.form !== null) bad.push('out of a loose form');
        \\  // An id that moves.
        \\  away.setAttribute('form', 'moves'); if (away.form !== null) bad.push('no form yet'); other.id = 'moves'; if (away.form !== other) bad.push('a new id'); other.id = 'gone'; if (away.form !== null) bad.push('an id that went');
        \\  const o = document.createElement('option'); if (o.form !== null) bad.push("a loose option's"); one.append(o); if (o.form !== owner) bad.push("an option's"); document.body.append(one); if (o.form !== null) bad.push("a loose select's option's");
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 5).join('; ');
        \\})()
    );
}

test "a textarea's value is its raw value with one kind of line break, and a button's type is one of three" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], t = document.createElement('textarea'), is = (what, want) => { for (let i = 0; i < 2; i++) if (t.value !== want) bad.push(what + ': ' + JSON.stringify(t.value)); };
        \\  is('empty', ''); t.textContent = 'one\ntwo'; is('its text', 'one\ntwo'); t.append('\r\nthree\rfour'); is('breaks', 'one\ntwo\nthree\nfour'); t.value = 'a\r\nb\rc'; is('set', 'a\nb\nc'); t.textContent = 'default'; is('its own', 'a\nb\nc'); if (t.defaultValue !== 'default') bad.push('its default');
        \\  t.value = '\u00e9\u{1f600}'; is('no ASCII', '\u00e9\u{1f600}'); t.value = null; is('null', ''); t.value = 'x'.repeat(5000); is('a long one', 'x'.repeat(5000)); if (t.type !== 'textarea' || t.textLength !== 5000) bad.push('its type');
        \\  const f = document.createElement('form'); f.append(t); f.reset(); is('reset', 'default');
        \\  const b = document.createElement('button'); for (const [value, type] of [[null, 'submit'], ['button', 'button'], ['RESET', 'reset'], ['submit', 'submit'], ['menu', 'submit'], ['', 'submit']]) { value === null ? b.removeAttribute('type') : b.setAttribute('type', value); if (b.type !== type || b.type !== type) bad.push('type=' + value + ': ' + b.type); }
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 5).join('; ');
        \\})()
    );
}

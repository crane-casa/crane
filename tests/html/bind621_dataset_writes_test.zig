//! Lane bind621 (GitHub #621): `el.dataset.id = 'a'` is the write `el.setAttribute('data-id', 'a')` is, and is made as that one
//! is: by the element's direct writer (engines/v8 named_members.zig `answerWrite`, Element.direct_setAttribute), where nothing
//! is told of the change.
//!
//! Chrome 160 takes 2,600 instructions for it, most of them V8's way to a named setter. It was 5,200 here: the name copied
//! out of V8, a context, a handle of the value, the value's copy, the attribute's name built on the heap, and the
//! DOM-algorithm bracket with a reaction scope in it.
//!
//! The first test counts, the second asks for what must stay the generic setter's, and the third compares: thousands of
//! names, written through the dataset and as the attribute HTML 3.2.6.6 says each one is. What the page sees in the last two
//! is Chrome 160's too, but for an attribute of that name in a namespace, where Firefox follows HTML
//! (DOMStringMap.call_setter).
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const direct = [_][]const u8{
    "const v = i & 1 ? 'aa' : 'bb'; el.dataset.x = v; if (el.getAttribute('data-x') === v) k++;",
    "el.dataset.firstName = 'n' + i; if (el.getAttribute('data-first-name') === 'n' + i) k++;",
    "el.dataset.x = 'same'; if (el.dataset.x === 'same') k++;",
    "el.dataset.x = ''; if (el.getAttribute('data-x') === '') k++;",
    // Names that are no identifiers.
    "el.dataset['a.b'] = 'v'; el.dataset['7'.concat('px')] = 'w'; if (el.getAttribute('data-a.b') === 'v' && el.getAttribute('data-7px') === 'w') k++;",
    // One String as the name and as the value.
    "el.dataset.word = 'word'; if (el.getAttribute('data-word') === 'word') k++;",
    // A new attribute each time.
    "el.dataset.come = 'c'; el.removeAttribute('data-come'); if (!el.hasAttribute('data-come')) k++;",
    // In no document, and of an element of SVG.
    "inner.dataset.x = 'i' + i; circle.dataset.x = 's' + i; if (inner.getAttribute('data-x') + circle.getAttribute('data-x') === 'i' + i + 's' + i) k++;",
    // A style that reads the attribute.
    "el.dataset.on = i & 1 ? 'yes' : 'no'; if (el.matches('[data-on=yes]') === !!(i & 1)) k++;",
};

test "a dataset's write that nothing is told of is the element's direct one, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.circle = doc.body.appendChild(doc.createElementNS('http://www.w3.org/2000/svg', 'circle')); el.dataset; inner.dataset; circle.dataset; 'ok'");
    var failed = false;
    inline for (direct) |write| {
        const before = try fixture.counter("direct_writes");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(write));
        const made = try fixture.counter("direct_writes") - before;
        const bracketed = try fixture.bindingEntries() - entries;
        if (made < 100 or bracketed != 0) {
            std.debug.print("{d} direct writes and {d} calls in the bracket: {s}\n", .{ made, bracketed, write });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "a dataset's write is told to whoever listens, converts what is no String and refuses what is no name" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\  const bad = [], is = (what, yes) => { if (!yes) bad.push(what); };
        \\  const thrown = (make) => { try { make(); return 'nothing'; } catch (e) { return e.name; } };
        \\  const data = el.dataset;
        \\  data.n = 5; data.o = { toString: () => 'made' }; data.z = null; data.u = undefined;
        \\  is('conversions', [el.getAttribute('data-n'), data.o, data.z, data.u].join() === '5,made,null,undefined');
        \\  is('a Symbol', thrown(() => { data.s = Symbol(); }) === 'TypeError' && data.s === undefined);
        \\  is('a hyphen before a letter', thrown(() => { data['a-b'] = 'x'; }) === 'SyntaxError' && !el.hasAttribute('data-a-b'));
        \\  data['a-B'] = 'x'; data['-'] = 'y'; data['a-'] = 'z'; is('other hyphens', el.getAttribute('data-a--b') === 'x' && el.getAttribute('data--') === 'y' && el.getAttribute('data-a-') === 'z');
        \\  for (const name of ['a b', 'a/b', 'a=', 'a>', 'a\tb']) is('no name: ' + name, thrown(() => { data[name] = 'x'; }) === 'InvalidCharacterError' && data[name] === undefined);
        \\  const long = 'v'.repeat(300); data.long = long; data['n'.repeat(80)] = 'l'; is('long ones', el.getAttribute('data-long') === long && el.getAttribute('data-' + 'n'.repeat(80)) === 'l');
        \\  data.caf\u00e9 = '\u00e9t\u00e9'; is('a letter that is not ASCII', el.getAttribute('data-caf\u00e9') === '\u00e9t\u00e9');
        \\  // The first attribute of that name is in a namespace: the dataset's is the one in none.
        \\  const spaced = document.createElement('p'); spaced.setAttributeNS('urn:1', 'data-s', 'first'); spaced.dataset.s = 'second';
        \\  is('a namespace', spaced.attributes.length === 2 && spaced.attributes[0].value === 'first' && spaced.attributes[1].value === 'second' && spaced.attributes[1].namespaceURI === null);
        \\  const heir = Object.create(data); heir.kept = 'own'; is('an heir', heir.kept === 'own' && Object.hasOwn(heir, 'kept') && !el.hasAttribute('data-kept'));
        \\  const seen = []; customElements.define('data-told', class extends HTMLElement { static observedAttributes = ['data-t']; attributeChangedCallback(...change) { seen.push(change.slice(0, 3).join()); } });
        \\  const told = document.body.appendChild(document.createElement('data-told')); told.dataset.t = 'one'; told.dataset.t = 'two'; told.dataset.other = 'three';
        \\  is('a custom element: ' + seen.join('; '), seen.join('; ') === 'data-t,,one; data-t,one,two');
        \\  const observer = new MutationObserver(() => {}); observer.observe(el, { attributes: true, attributeOldValue: true });
        \\  data.w = 'one'; data.w = 'two'; const records = observer.takeRecords(); observer.disconnect();
        \\  is('an observer', records.length === 2 && records[1].attributeName === 'data-w' && records[1].oldValue === 'one' && records[0].oldValue === null);
        \\  const attr = el.getAttributeNode('data-w'); data.w = 'three'; is('an Attr node', attr.value === 'three' && attr.ownerElement === el);
        \\  bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
}

test "a dataset writes the attribute HTML says a name is, for any name" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\  let state = 12345; const random = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
        \\  const letters = 'abcxyzABCXYZ--..09_ \u00e9'; const bad = [];
        \\  const one = document.createElement('p'), other = document.createElement('p');
        \\  for (let step = 0; step < 4000 && bad.length < 4; step++) {
        \\    let name = ''; for (let i = random(9); i >= 0; i--) name += letters[random(letters.length)];
        \\    const value = random(3) === 0 ? '' : 'v' + random(20); let threw = '', wanted = '';
        \\    try { one.dataset[name] = value; } catch (e) { threw = e.name; }
        \\    if (/-[a-z]/.test(name)) wanted = 'SyntaxError'; else try { other.setAttributeNS(null, 'data-' + name.replace(/[A-Z]/g, (c) => '-' + c.toLowerCase()), value); } catch (e) { wanted = e.name; }
        \\    if (threw !== wanted) bad.push(JSON.stringify(name) + ' threw ' + threw + ', not ' + wanted);
        \\    if (random(5) === 0 && one.attributes.length > 3) { const gone = one.attributes[random(one.attributes.length)].name; one.removeAttribute(gone); other.removeAttribute(gone); }
        \\    if (one.outerHTML !== other.outerHTML) bad.push(JSON.stringify(name) + ': ' + one.outerHTML + ', not ' + other.outerHTML);
        \\  }
        \\  bad.length === 0 ? 'ok' : bad.join('\n');
        \\}
    );
}

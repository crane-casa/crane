//! `document.all` (HTML 2.6.2.1; GitHub #226): every element of the document, in tree order and as the tree is now, by index
//! and by the ID or the name that it is known by.
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const page =
    \\document.body.innerHTML = '<a name=two id=first></a><div name=div id=only></div><p id=both></p><img name=both><form name=f id=two></form><section></section>';
    \\globalThis.host = document.body.lastChild;
    \\globalThis.ids = (list) => list instanceof HTMLCollection ? [...list].map((e) => e.localName + '#' + e.id).join(' ') : String(list && list.localName);
    \\globalThis.all = (name, wanted) => { for (const [what, got, want] of wanted) if (String(got) !== String(want)) return name + ', ' + what + ': ' + got + ', not ' + want; return 'ok'; };
    \\'ok'
;

test "document.all has every element of the document, and answers for the tree as it is" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const list = document.all, first = list.length, every = document.querySelectorAll('*');
        \\  let said = all('at first', [
        \\    ['length', list.length, every.length], ['each by its index', [...every].every((e, i) => list[i] === e && list.item(i) === e && list.item(String(i)) === e && list(i) === e), true],
        \\    ['past the end', [list[first], list.item(first), list(first), list.item(), list()].map((x) => x === undefined ? 'u' : x === null ? 'n' : 'x').join(''), 'unnnn'], ['the same object', list === document.all, true],
        \\    ['no text and no comment', (host.append('text', document.createComment('x')), list.length), first],
        \\  ]);
        \\  if (said !== 'ok') return said;
        \\  // It holds another document's elements for as long as they are not in this one.
        \\  const added = document.createElement('b');
        \\  added.append(document.createElement('i'));
        \\  if (list.length !== first) return 'elements in no document';
        \\  host.prepend(added);
        \\  said = all('two more', [['length', list.length, first + 2], ['their places', [list[first] === added, list[first + 1] === added.firstChild], 'true,true']]);
        \\  if (said !== 'ok') return said;
        \\  added.remove();
        \\  const shadow = host.attachShadow({ mode: 'open' });
        \\  shadow.innerHTML = '<u id=in></u>';
        \\  return all('without them, and a shadow tree', [['length', list.length, first], ['an ID in the shadow tree', list.in, undefined]]);
        \\})()
    );
}

test "document.all finds elements by ID, and by name those that have one: one element, a live collection of several, or nothing" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const list = document.all, ways = [(n) => list.namedItem(n), (n) => list.item(n), (n) => list(n)];
        \\  for (const [name, wanted] of [['first', 'a'], ['only', 'div'], ['div', 'null'], ['f', 'form'], ['two', 'a#first form#two'], ['both', 'p#both img#'], ['none', 'null'], ['', 'null'], ['FIRST', 'null']]) {
        \\    for (const way of ways) if (ids(way(name)) !== wanted) return name + ' by ' + way + ': ' + ids(way(name));
        \\    if (ids(list[name]) !== (wanted === 'null' ? 'undefined' : wanted)) return name + ' by the getter: ' + ids(list[name]);
        \\  }
        \\  // Several of one name are a live collection, one for as long as script holds it.
        \\  const two = list.two;
        \\  let said = all('two', [['the same', [two === list.two, two === list.namedItem('two'), two === list('two')], 'true,true,true'], ['length', two.length, 2]]);
        \\  if (said !== 'ok') return said;
        \\  document.querySelector('form').id = 'other';
        \\  said = all('one of them renamed', [['the collection', ids(two), 'a#first'], ['the name', ids(list.two), 'a'], ['the new one', ids(list.other), 'form']]);
        \\  if (said !== 'ok') return said;
        \\  document.querySelector('a').remove();
        \\  said = all('the other removed', [['the collection', two.length, 0], ['the name', list.two, undefined], ['namedItem()', list.namedItem('two'), null]]);
        \\  if (said !== 'ok') return said;
        \\  // The names it has: each ID, and each name of the elements that are known by one, in tree order.
        \\  document.body.innerHTML = '<img name=n id=i><img name=i id=n><b name=no id=yes></b><input name=x><input id=x>';
        \\  return all('its own names', [['the names', Object.getOwnPropertyNames(list).filter((n) => !/^\d+$/.test(n)), 'i,n,yes,x'], ['a name of none', 'no' in list, false], ['of an ID', 'yes' in list, true], ['typeof', typeof list + ' ' + (list == null) + ' ' + !list, 'undefined true true']]);
        \\})()
    );
}

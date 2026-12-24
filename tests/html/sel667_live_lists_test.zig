//! A live list of elements stands until something changes that it is of (GitHub #1112): an element that comes, goes or moves, and another value
//! of what it asks its elements for - a class of the ones that it wants, a name, whether there is an address. A page that goes over a list and
//! sets something of each element walked the whole page once for every element of it.
//!
//! The first test counts the walks after changes that a list is not of, for each kind of list, and after each reads it as it is; the second
//! asks lists for elements by their names; the third changes four trees at random, in documents of both modes and one of XML, and reads
//! lists of every kind in between, in every way there is, against a walk written out in script. A Debug build compares a list that stands
//! with a walk at every read, here and in every other test.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const Fixture = @import("bind621_page.zig").Fixture;

const page =
    \\document.body.innerHTML = '<section class=k><p class="k on">a<b>b</b></p><a id=mark class="k here" name=n href=#x>text</a><img name=n><map><area href=#y></map></section>' +
    \\  '<form id=f><input name=n><select><option>1<option>2</select></form><embed><script type=x/y></script><table><tr><td>1<td>2<tr><td class=k>3</table><a name=m>last</a>';
    \\globalThis.section = document.querySelector('section'); globalThis.mark = document.getElementById('mark'); globalThis.table = document.querySelector('table');
    \\globalThis.select = document.querySelector('select');
    \\globalThis.changes = {
    \\  title: (i) => { mark.title = 't' + i; },
    \\  data: (i) => { mark.dataset.i = i; },
    \\  style: (i) => { mark.style.color = i % 2 ? 'red' : 'blue'; },
    \\  text: (i) => { mark.firstChild.data = 't' + i; },
    \\  content: (i) => { mark.textContent = 't' + i; },
    \\  comment: () => { mark.append(document.createComment('')); mark.lastChild.remove(); },
    \\  value: (i) => { document.querySelector('input').value = 'v' + i; },
    \\  elsewhere: () => { const loose = document.createElement('div'); loose.innerHTML = '<b class=k>1</b><img name=n>'; loose.firstChild.remove(); loose.className = 'k'; },
    \\  // Of the attributes that a list may be of, each another way: another class, a value where only being there is asked.
    \\  class: () => { mark.classList.toggle('new'); },
    \\  id: (i) => { mark.id = 'mark' + i; },
    \\  href: (i) => { mark.href = '#' + i; },
    \\  name: (i) => { mark.name = 'n' + i % 2; },
    \\  itsClass: () => { mark.classList.toggle('k'); },
    \\  itsHref: () => { mark.toggleAttribute('href'); },
    \\  itsName: () => { mark.toggleAttribute('name'); },
    \\};
    \\'ok'
;

/// What makes a list, and the changes that it is of beside an element that comes or goes.
const lists = [_]struct { []const u8, []const []const u8 }{
    .{ "document.getElementsByTagName('b')", &.{} },
    .{ "document.getElementsByTagName('*')", &.{} },
    .{ "section.getElementsByTagName('a')", &.{} },
    .{ "document.getElementsByTagNameNS('*', 'b')", &.{} },
    .{ "document.getElementsByClassName('k')", &.{"itsClass"} },
    .{ "document.getElementsByClassName('here k')", &.{"itsClass"} },
    .{ "section.getElementsByClassName('on')", &.{} },
    .{ "document.getElementsByName('n')", &.{ "name", "itsName" } },
    .{ "document.images", &.{} },
    .{ "document.links", &.{"itsHref"} },
    .{ "document.anchors", &.{"itsName"} },
    .{ "document.forms", &.{} },
    .{ "document.embeds", &.{} },
    .{ "document.scripts", &.{} },
    .{ "table.rows", &.{} },
    .{ "table.tBodies", &.{} },
    .{ "table.rows[0].cells", &.{} },
    .{ "select.options", &.{} },
};

const changes = [_][]const u8{
    "title", "data",     "style",   "text",    "content", "comment", "value", "elsewhere", "class", "id", "href",
    "name",  "itsClass", "itsHref", "itsName",
};

fn isOneOf(name: []const u8, all: []const []const u8) bool {
    for (all) |one| if (std.mem.eql(u8, one, name)) return true;
    return false;
}

test "a change that a live list is not of leaves it as it was found" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    var walked: usize = 0;
    for (lists) |of| {
        const list, const touched = of;
        errdefer std.debug.print("{s}\n", .{list});
        var source: [1024]u8 = undefined;
        var others: std.Io.Writer = .fixed(&source);
        try others.print("globalThis.list = {s}; globalThis.others = [", .{list});
        for (changes) |change| if (!isOneOf(change, touched)) try others.print("'{s}', ", .{change});
        // The lists before this one stand until something changes that they are of, or they are collected, and one such change ends every
        // list that is of an attribute: each change once, before any walk is counted.
        try others.writeAll("]; for (const name of others) changes[name](10); globalThis.found = [...list]; found.length ? 'ok' : 'empty'");
        try fixture.expectOk(others.buffered());
        var made: dom.work_counts.Counts = .{};
        const counting = dom.work_counts.overrideForTest(&made);
        defer counting.restore();
        try fixture.expectOk("(() => { for (const name of others) for (let i = 0; i < 10; i++) { changes[name](i); list.length; list[0]; } return 'ok'; })()");
        try fixture.expectOk("found.length === list.length && found.every((e, i) => list[i] === e) ? 'ok' : 'another list'");
        walked += made.lists_filled;
        // Which ones it was walked for, one after another.
        if (made.lists_filled != 0) for (changes) |change| {
            if (isOneOf(change, touched)) continue;
            made = .{};
            try fixture.expectOk(try std.fmt.bufPrint(&source, "(() => {{ list.length; for (let i = 0; i < 10; i++) {{ changes.{s}(i); list.length; }} return 'ok'; }})()", .{change}));
            if (made.lists_filled != 0) std.debug.print("{s} was walked {d} times in ten changes that it is not of: {s}\n", .{ list, made.lists_filled, change });
        } else std.debug.print("{s} was walked again in all of the changes together\n", .{list});
        // It is walked again after one that it is of. What it is then is the third test's.
        for (touched) |change| {
            made = .{};
            try fixture.expectOk(try std.fmt.bufPrint(&source, "(() => {{ list.length; for (let i = 0; i < 10; i++) {{ changes.{s}(i); list.length; }} return 'ok'; }})()", .{change}));
            try testing.expect(made.lists_filled >= 1);
        }
    }
    try testing.expectEqual(0, walked);
}

test "a live list that is asked for an element by name is asked again after another ID or name, and after nothing else" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\{
        \\const bad = [], links = document.getElementsByTagName('a'), classed = document.getElementsByClassName('k'), [first, second] = links;
        \\const is = (when, list, name, want) => { for (let i = 0; i < 3; i++) if (list[name] !== (want ?? undefined) || list.namedItem(name) !== want || name in list !== !!want) { bad.push(when + ': ' + name); break; } };
        \\is('at first', links, 'mark', first); is('at first', links, 'm', second); is('at first', links, 'none', null); is('at first', classed, 'n', first);
        \\first.id = 'another'; is('an ID', links, 'mark', null); is('an ID', links, 'another', first); is('an ID', classed, 'another', first);
        \\second.name = 'another'; is('a name behind it', links, 'another', first); is('a name behind it', links, 'm', null);
        \\first.removeAttribute('id'); is('no ID', links, 'another', second); is('no ID', classed, 'another', null);
        \\first.name = 'another'; is('a name before it', links, 'another', first); is('a name before it', classed, 'another', first); is('a name before it', links, 'n', null);
        \\first.className = 'on'; is('no class', classed, 'another', null); is('no class', links, 'another', first);
        \\first.remove(); is('gone', links, 'another', second); second.toggleAttribute('name'); is('no name', links, 'another', null);
        \\bad.length ? bad.join('; ') : 'ok';
        \\}
    );
    var made: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&made);
    defer counting.restore();
    try fixture.expectOk(page);
    try fixture.expectOk("globalThis.links = document.getElementsByTagName('a'); links.mark === mark && links.m.name === 'm' ? 'ok' : 'wrong'");
    made = .{};
    try fixture.expectOk("(() => { for (let i = 0; i < 20; i++) { changes.title(i); changes.class(i); changes.content(i); changes.href(i); if (links.mark !== mark || links.none !== undefined) return 'at ' + i; } return 'ok'; })()");
    try testing.expectEqual(0, made.lists_filled);
}

/// A walk in script for each kind of list, and what the page may do between two reads.
const model =
    \\globalThis.html = 'http://www.w3.org/1999/xhtml'; globalThis.svg = 'http://www.w3.org/2000/svg';
    \\globalThis.below = (root) => { const found = [], go = (n) => { for (let c = n.firstChild; c; c = c.nextSibling) if (c.nodeType === 1) { found.push(c); go(c); } }; go(root); return found; };
    \\globalThis.documentOf = (n) => n.ownerDocument ?? n;
    \\globalThis.classed = (names) => (root) => {
    \\  const fold = documentOf(root).compatMode === 'BackCompat' ? (s) => s.toLowerCase() : (s) => s, wanted = names.split(' ').map(fold);
    \\  return below(root).filter((e) => { const has = (e.getAttribute('class') ?? '').split(/[ \t\n\f\r]+/).map(fold); return wanted.every((one) => has.includes(one)); });
    \\};
    \\// "If root's node document is an HTML document" is asked once, when the list is made (`inHtml`); which mode its document has at each read.
    \\globalThis.tagged = (name) => (root, inHtml) => {
    \\  const lower = inHtml ? name.toLowerCase() : name;
    \\  return below(root).filter((e) => name === '*' || (e.prefix ? e.prefix + ':' + e.localName : e.localName) === (e.namespaceURI === html ? lower : name));
    \\};
    \\globalThis.inNamespace = (namespace, name) => (root) => below(root).filter((e) => (namespace === '*' || e.namespaceURI === namespace) && (name === '*' || e.localName === name));
    \\globalThis.ofHtml = (names, attribute) => (root) => below(root).filter((e) => e.namespaceURI === html && names.includes(e.localName) && (!attribute || e.hasAttribute(attribute)));
    \\globalThis.childrenOf = (n, ...names) => [...n.childNodes].filter((e) => e.namespaceURI === html && names.includes(e.localName));
    \\globalThis.kinds = [
    \\  ...['k', 'm k', 'K', 'k k', 'm', 'none'].map((names) => ({ what: 'class ' + names, make: (r) => r.getElementsByClassName(names), walk: classed(names) })),
    \\  ...['b', 'B', '*', 'a', 's:a', 'x-y', 'none'].map((name) => ({ what: 'tag ' + name, make: (r) => r.getElementsByTagName(name), walk: tagged(name) })),
    \\  ...[['*', 'b'], [html, '*'], [svg, 'a'], ['*', '*']].map((of) => ({ what: 'namespace ' + of, make: (r) => r.getElementsByTagNameNS(...of), walk: inNamespace(...of) })),
    \\];
    \\globalThis.documentKinds = [
    \\  ...['n', 'm', 'none'].map((name) => ({ what: 'name ' + name, make: (d) => d.getElementsByName(name), walk: (d) => below(d).filter((e) => e.namespaceURI === html && e.getAttribute('name') === name) })),
    \\  { what: 'images', make: (d) => d.images, walk: ofHtml(['img']) }, { what: 'forms', make: (d) => d.forms, walk: ofHtml(['form']) }, { what: 'embeds', make: (d) => d.embeds, walk: ofHtml(['embed']) },
    \\  { what: 'scripts', make: (d) => d.scripts, walk: ofHtml(['script']) }, { what: 'links', make: (d) => d.links, walk: ofHtml(['a', 'area'], 'href') }, { what: 'anchors', make: (d) => d.anchors, walk: ofHtml(['a'], 'name') },
    \\];
    \\// Of an element of its own kind.
    \\globalThis.ownKinds = {
    \\  table: [
    \\    { what: 'rows', make: (t) => t.rows, walk: (t) => [...childrenOf(t, 'thead').flatMap((s) => childrenOf(s, 'tr')), ...childrenOf(t, 'tr', 'tbody').flatMap((s) => s.localName === 'tr' ? [s] : childrenOf(s, 'tr')), ...childrenOf(t, 'tfoot').flatMap((s) => childrenOf(s, 'tr'))] },
    \\    { what: 'tBodies', make: (t) => t.tBodies, walk: (t) => childrenOf(t, 'tbody') },
    \\  ],
    \\  tbody: [{ what: 'rows of a part', make: (s) => s.rows, walk: (s) => childrenOf(s, 'tr') }],
    \\  tr: [{ what: 'cells', make: (r) => r.cells, walk: (r) => childrenOf(r, 'td', 'th') }],
    \\  map: [{ what: 'areas', make: (m) => m.areas, walk: ofHtml(['area']) }],
    \\};
    \\'ok'
;

const play =
    \\globalThis.play = (seed, steps) => {
    \\  const random = (n) => { seed = (Math.imul(seed, 1103515245) + 12345) & 0x7fffffff; return (seed >>> 8) % n; }, pick = (all) => all[random(all.length)];
    \\  // A document of each mode, one of XML, a tree in none and one in the shadow of an element of the page's.
    \\  const quirks = new DOMParser().parseFromString('<div></div>', 'text/html'), xml = document.implementation.createDocument(html, 'html');
    \\  const box = document.body.appendChild(document.createElement('div')), host = document.body.appendChild(document.createElement('div')), loose = document.createElement('div');
    \\  const shade = host.attachShadow({ mode: 'open' }).appendChild(document.createElement('div'));
    \\  const tops = [box, box, quirks.body.firstChild, xml.documentElement, loose, shade], documents = [document, quirks, xml];
    \\  if (quirks.compatMode !== 'BackCompat' || document.compatMode !== 'CSS1Compat') return 'the modes';
    \\  const classes = ['', 'k', 'K', 'k m', 'm\tk\n', 'x', 'on k', 'm k K', 'km'], names = ['n', 'm', 'q', ''], attributes = ['class', 'id', 'name', 'href'];
    \\  const tags = ['b', 'a', 'img', 'p', 'area', 'map', 'form', 'embed', 'script', 'x-y', 'table', 'thead', 'tbody', 'tr', 'td', 'div', 'div'];
    \\  const make = (d) => {
    \\    const e = random(8) ? d.createElementNS(html, pick(tags)) : d.createElementNS(svg, pick(['a', 's:a', 'b']));
    \\    if (e.localName === 'script') e.setAttribute('type', 'x/y');
    \\    if (random(2)) e.setAttribute('class', pick(classes)); if (!random(3)) e.setAttribute(pick(attributes), pick(names));
    \\    return e;
    \\  };
    \\  const pieces = ['<b class="k">x</b><a href="#y" name="n">y</a>', '<p><b name="m"><img class="m k" name="n" /></b></p>', 'only text', '', '<table><tbody><tr><td class="K">1</td><td>2</td></tr></tbody></table>', '<map><area href="#" class="k" /></map><!--c-->'];
    \\  let gone = [];
    \\  const fill = (d) => { const many = d.createDocumentFragment(); for (let i = random(3); i >= 0; i--) { const e = make(d); e.append('t', make(d)); many.append(e); } return many; };
    \\  // `e` is an element below one of the tops, `at` one of those or a top.
    \\  const ops = {
    \\    class: (e) => e.setAttribute('class', pick(classes)), toggle: (e) => e.classList.toggle(pick(['k', 'm', 'K', 'x'])), nameOrId: (e) => e.setAttribute(pick(['id', 'name']), pick(names)),
    \\    href: (e) => e.setAttribute('href', '#' + random(3)), without: (e) => e.removeAttribute(pick(attributes)), there: (e) => e.toggleAttribute(pick(['name', 'href'])),
    \\    foreign: (e) => e.setAttributeNS('urn:x', 'x:' + pick(attributes), 'k'), attr: (e) => { const own = e.getAttributeNode(pick(attributes)); if (own) own.value = pick([...classes, ...names]); },
    \\    taken: (e) => { const own = e.getAttributeNode(pick(attributes)); if (own) { e.removeAttributeNode(own); if (random(2)) e.setAttributeNode(own); } },
    \\    title: (e) => e.setAttribute('title', random(9)), data: (e) => e.setAttribute('data-x', random(9)), style: (e) => e.setAttribute('style', pick(['color: red', '', 'top: 1px'])),
    \\    text: (e) => { for (const c of e.childNodes) if (c.nodeType === 3) { c.data = 'd' + random(9); break; } }, append: (e) => e.append('t'), normalize: (e) => e.normalize(), textContent: (e) => { e.textContent = pick(['', 't']); },
    \\    come: (e, at) => at.append(make(documentOf(at))), first: (e, at) => at.insertBefore(make(documentOf(at)), at.firstChild), several: (e, at) => at.append(fill(documentOf(at))), before: (e) => e.before(make(documentOf(e)), 't'),
    \\    go: (e) => { e.remove(); gone.push(e); }, back: (e, at) => { if (gone.length) at.append(gone.splice(random(gone.length), 1)[0]); },
    \\    move: (e, at) => { if (!e.contains(at)) at.insertBefore(e, pick([null, at.firstChild])); }, movedBefore: (e, at) => { if (!e.contains(at) && e.getRootNode() === at.getRootNode()) at.moveBefore(e, pick([null, at.firstChild])); },
    \\    clone: (e, at) => at.append(e.cloneNode(true)), imported: (e, at) => at.append(documentOf(at).importNode(e, true)), adopted: (e, at) => { pick(documents).adoptNode(e); if (random(2) && !e.contains(at)) at.append(e); else gone.push(e); },
    \\    inner: (e) => { e.innerHTML = pick(pieces); }, adjacent: (e) => e.insertAdjacentHTML(pick(['beforebegin', 'afterbegin', 'beforeend', 'afterend']), pick(pieces)), outer: (e) => { e.outerHTML = pick(pieces); },
    \\    replaced: (e) => e.replaceWith(make(documentOf(e)), 't'), children: (e) => e.replaceChildren(make(documentOf(e)), 't', make(documentOf(e))), child: (e, at) => { const old = at.firstChild; if (old && !old.contains(e) && !e.contains(at)) old.replaceWith(e); },
    \\    range: (e, at) => { const r = documentOf(e).createRange(); r.setStart(e, 0); r.setEnd(e, e.childNodes.length >> 1); if (random(2)) r.deleteContents(); else e.append(r.extractContents()); },
    \\    surrounded: (e) => { const r = documentOf(e).createRange(); r.selectNode(e); r.surroundContents(documentOf(e).createElementNS(html, pick(['b', 'p', 'div']))); },
    \\    shade: () => { if (host.isConnected) host.remove(); else document.body.append(host); },
    \\  };
    \\  const ways = Object.keys(ops), all = () => [box, quirks.body.firstChild, xml.documentElement, loose, shade].flatMap(below);
    \\  const made = (root, kind) => { const inHtml = documentOf(root).contentType === 'text/html'; return { root, kind, list: kind.make(root), walk: () => kind.walk(root, inHtml) }; };
    \\  const listOf = () => {
    \\    if (random(3) === 0) return made(pick(documents), pick([...kinds, ...documentKinds]));
    \\    const nodes = [...all(), ...tops], own = nodes.filter((e) => e.namespaceURI === html && ownKinds[e.localName]);
    \\    if (own.length && random(3) === 0) { const root = pick(own); return made(root, pick(ownKinds[root.localName])); }
    \\    return made(pick(nodes), pick(kinds));
    \\  };
    \\  const lists = Array.from({ length: 14 }, listOf);
    \\  const named = (want, name) => name === '' ? undefined : want.find((e) => e.id === name || (e.namespaceURI === html && e.getAttribute('name') === name));
    \\  const wrong = ({ list, walk }) => {
    \\    const want = walk(), k = random(want.length + 2);
    \\    switch (random(6)) {
    \\      case 0: return list[k] !== want[k];
    \\      case 1: return list.item(k) !== (want[k] ?? null) || list.length !== want.length;
    \\      case 2: { const items = [...list]; return items.length !== want.length || items.some((e, i) => e !== want[i]); }
    \\      case 3: { for (let i = 0; i <= want.length; i++) if (list[i] !== want[i]) return true; return false; }
    \\      case 4: { const name = pick(names); return list instanceof HTMLCollection && (list[name] !== named(want, name) || list.namedItem(name) !== (named(want, name) ?? null)); }
    \\      case 5: return list.length !== want.length || list[want.length - 1] !== want.at(-1);
    \\    }
    \\  };
    \\  const done = [];
    \\  for (let step = 0; step < steps; step++) {
    \\    const nodes = all(), way = pick(ways), at = pick([...nodes, ...tops]), e = nodes.length ? pick(nodes) : null;
    \\    if (e || ['come', 'first', 'several', 'back'].includes(way)) { ops[way](e, at); done.push(way); } else ops.several(null, pick(tops));
    \\    if (nodes.length > 90) for (const top of tops) if (random(2)) { top.replaceChildren(); done.push('emptied'); }
    \\    if (gone.length > 12) gone = [];
    \\    if (random(4) === 0) lists[random(lists.length)] = listOf();
    \\    for (let i = step % 60 === 59 ? 0 : lists.length - random(4); i < lists.length; i++) {
    \\      const one = step % 60 === 59 ? lists[i] : pick(lists);
    \\      if (wrong(one)) return 'step ' + step + ', ' + one.kind.what + ' of ' + one.root.nodeName + ' in ' + documents.indexOf(documentOf(one.root)) + ': ' + one.list.length + ' for ' + one.walk().length + ', after ' + done.slice(-6);
    \\    }
    \\  }
    \\  box.remove(); host.remove();
    \\  return 'ok';
    \\};
    \\'ok'
;

test "live lists are what a walk in script finds after any changes, in any order" {
    for (0..4) |seed| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(model);
        try fixture.expectOk(play);
        var source: [64]u8 = undefined;
        try fixture.expectOk(try std.fmt.bufPrint(&source, "play({d}, 1500)", .{seed + 1}));
    }
}

/// Lists of a page of 100 rows, and the place of the first element of each among the elements below its root.
const firsts = [_]struct { []const u8, u64 }{
    .{ "document.getElementsByTagName('p')", 5 },
    .{ "document.getElementsByTagName('html')", 1 },
    .{ "document.getElementsByTagName('*')", 1 },
    .{ "document.getElementsByTagNameNS('*', 'b')", 7 },
    .{ "document.getElementsByClassName('k')", 5 },
    .{ "document.images", 8 },
    .{ "document.links", 6 },
    .{ "document.body.getElementsByTagName('p')", 1 },
};

test "a live list is walked for as far as script asks" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // html, head, title, body, p, a, b, img, ...
    try fixture.expectOk(
        \\document.body.innerHTML = '<p class=k><a href=#x><b>1</b></a><img></p>'.repeat(100);
        \\globalThis.extra = document.createElement('i'); globalThis.all = document.querySelectorAll('*').length;
        \\all === 404 ? 'ok' : 'another page: ' + all
    );
    var source: [512]u8 = undefined;
    for (firsts) |first| {
        const list, const place = first;
        errdefer std.debug.print("{s}\n", .{list});
        var made: dom.work_counts.Counts = .{};
        const counting = dom.work_counts.overrideForTest(&made);
        defer counting.restore();
        // An element comes, so what the list had is nothing to it.
        try fixture.expectOk(try std.fmt.bufPrint(&source, "globalThis.list = {s}; document.body.append(extra); list[0].nodeType === 1 && list.item(0) === list[0] ? 'ok' : 'no'", .{list}));
        try testing.expectEqual(place, made.list_elements);
        // One after another: no element is come to twice, whatever is asked in between.
        try fixture.expectOk("(() => { extra.remove(); let k = 0; while (list[k]) k++; return list.length === k && list[k] === undefined && list[0] && [...list].length === k ? 'ok' : 'no'; })()");
        try testing.expect(made.list_elements <= place + 404);
        made = .{};
        try fixture.expectOk("extra.isConnected ? extra.remove() : document.body.append(extra); [...list].length === list.length ? 'ok' : 'no'");
        try testing.expect(made.list_elements <= 405);
    }
}

/// Whether the page's document looks at its changes for a live list.
fn watches(fixture: *Fixture) !bool {
    const context = fixture.browser.current_context orelse return error.NoPage;
    const counts = dom.refcount.documentCounts(context.document_instance orelse return error.NoDocument) orelse return error.NoCounts;
    return counts.version.lists_watch;
}

test "a document looks at its changes for as long as a list stands: a collected one stands no more" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try testing.expect(!try watches(&fixture));
    for (lists) |of| {
        errdefer std.debug.print("{s}\n", .{of[0]});
        var source: [256]u8 = undefined;
        // One that is read, by name too, and one that nobody read.
        try fixture.expectOk(try std.fmt.bufPrint(&source, "(() => {{ const list = {s}; document.getElementsByTagName('i'); return list.length && list.length && list[0] && (list.none ?? 'ok'); }})()", .{of[0]}));
        try testing.expect(try watches(&fixture));
        // (A document's own collections, a table's and a select's are the same objects for as long as those live.)
        if (std.mem.indexOf(u8, of[0], "getElements") != null) {
            try fixture.collect();
            try fixture.expectOk("'ok'");
            try testing.expect(!try watches(&fixture));
        }
        // An element that comes ends it too, until a list is read again.
        try fixture.expectOk(try std.fmt.bufPrint(&source, "globalThis.list = {s}; list.length; document.body.append('text'); 'ok'", .{of[0]}));
        try testing.expect(try watches(&fixture));
        try fixture.expectOk("document.body.append(document.createElement('i')); 'ok'");
        try testing.expect(!try watches(&fixture));
        try fixture.expectOk("list.length; 'ok'");
        try testing.expect(try watches(&fixture));
        try fixture.expectOk("document.body.lastChild.remove(); globalThis.list = null; 'ok'");
        try testing.expect(!try watches(&fixture));
    }
}

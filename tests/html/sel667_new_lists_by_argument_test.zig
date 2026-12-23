//! `element.getElementsByClassName('x')`, `getElementsByTagName()` and `document.getElementsByName()` answer from the call's own words
//! whether the list is one that was asked for before or a new one (codegen direct_members.zig). A page asks a list of each row that it
//! makes or comes to, reads it once and drops it (jQuery's `$(row).find('.cell')`), and the general way into a member that makes an object
//! was most of what that cost (GitHub #945).
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const page =
    \\globalThis.host = doc.body.appendChild(doc.createElement('section'));
    \\host.innerHTML = '<p class="a row"><b class=x name=n>1</b></p><p class=a><b class=x>2</b><i name=n>3</i></p><p class=c><b>4</b></p><svg><g/><B/></svg><template><b class=x>5</b></template>';
    \\globalThis.rows = Array.from({ length: 200 }, (_, i) => { const row = doc.createElement('div'); row.innerHTML = i % 3 ? '<u class=cell>' + i + '</u><u class=cell></u><s></s>' : ''; return row; });
    \\globalThis.other = doc.implementation.createHTMLDocument('');
    \\other.body.innerHTML = host.innerHTML;
    \\globalThis.xml = new DOMParser().parseFromString('<r><B class="x"/><b xmlns="http://www.w3.org/1999/xhtml"/><b/><p:b xmlns:p="urn:p" name="n"/></r>', 'application/xml');
    \\'ok'
;

test "a new list by argument is made in the call, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    // The first list of a realm takes the long way.
    try fixture.expectOk("host.getElementsByTagName('q'); doc.getElementsByName('q'); 'ok'");
    inline for (.{
        "if (rows[i].getElementsByTagName('u') !== null) k++;",
        "if (rows[i].getElementsByClassName('cell') !== null) k++;",
        "if (rows[i].getElementsByTagName('*') !== null) k++;",
        "if (host.getElementsByClassName('x') !== null) k++;",
        "if (doc.getElementsByTagName('b') !== null) k++;",
        "if (doc.getElementsByName('n') !== null) k++;",
    }) |body| {
        errdefer std.debug.print("asked: {s}\n", .{body});
        const made = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_member_calls") - made);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
}

test "a list by argument is live, is the one that was asked for before, and has what a walk of the tree finds" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const below = (root, test) => { const found = [], walker = document.createTreeWalker(root, 1); while (walker.nextNode()) if (test(walker.currentNode)) found.push(walker.currentNode); return found; };
        \\  const lower = (text) => text.replace(/[A-Z]/g, (c) => c.toLowerCase()), HTML = 'http://www.w3.org/1999/xhtml';
        \\  const checks = [];
        \\  for (const [name, root] of Object.entries({ doc, host, other, xml, r: xml.documentElement, row: rows[1], empty: rows[0] })) {
        \\    const html = (root.ownerDocument ?? root).contentType === 'text/html', of = root.nodeType === 9 ? Document : Element;
        \\    for (const text of ['b', 'B', '*', 'u', 'none', 'p:b', 'a-name-of-more-than-sixteen-letters', ''])
        \\      checks.push([name + ' tag ' + text, () => root.getElementsByTagName(text), (e) => text === '*' || e.nodeName !== undefined && (e.prefix ? e.prefix + ':' : '') + e.localName === (html && e.namespaceURI === HTML ? lower(text) : text)]);
        \\    for (const text of ['x', 'a', 'row a', ' a  row ', 'X', 'cell', 'a-class-of-more-than-sixteen-letters'])
        \\      checks.push([name + ' class ' + text, () => root.getElementsByClassName(text), (e) => text.trim().split(/ +/).every((c) => e.classList.contains(c))]);
        \\    for (const [space, text] of [['*', 'b'], ['*', '*'], [HTML, 'b'], [HTML, '*'], ['', 'b'], [null, 'b'], ['urn:p', 'b'], ['urn:p', '*'], ['urn:none', '*']])
        \\      checks.push([name + ' in ' + space + ' ' + text, () => root.getElementsByTagNameNS(space, text), (e) => (space === '*' || (space || null) === e.namespaceURI) && (text === '*' || text === e.localName)]);
        \\    if (root.nodeType === 9) for (const text of ['n', 'm', '']) checks.push([name + ' name ' + text, () => root.getElementsByName(text), (e) => e.namespaceURI === HTML && e.getAttribute('name') === text]);
        \\  }
        \\  const roots = { doc, host, other, xml, r: xml.documentElement, row: rows[1], empty: rows[0] };
        \\  const lists = checks.map(([, ask]) => ask());
        \\  const compare = (when) => {
        \\    for (let i = 0; i < checks.length; i++) {
        \\      const [what, ask, test] = checks[i], want = below(roots[what.split(' ')[0]], test), list = lists[i];
        \\      if (ask() !== list) return when + ', ' + what + ': another list';
        \\      if (list.length !== want.length || want.some((e, at) => list[at] !== e || list.item(at) !== e) || list[want.length] !== undefined || list.item(want.length) !== null) return when + ', ' + what + ': ' + list.length + ' for ' + want.length;
        \\      if ([...list].length !== want.length) return when + ', ' + what + ': its Array';
        \\    }
        \\    return '';
        \\  };
        \\  // Two lists of one text are two when their kind, their root or their argument is another.
        \\  if (new Set(lists).size !== lists.length - Object.keys(roots).length) return 'one list for two: ' + new Set(lists).size + ' of ' + lists.length;
        \\  for (const [when, change] of [
        \\    ['at first', () => {}],
        \\    ['more of them', () => { for (const root of [host, other.body, xml.documentElement, rows[1], rows[0]]) { const e = root.ownerDocument.createElementNS(HTML, 'b'); e.className = 'a x row cell'; e.setAttribute('name', 'n'); root.prepend(e); root.append(e.cloneNode(true), root.ownerDocument.createElementNS('urn:p', 'q:b')); } }],
        \\    ['other classes and names', () => { host.firstChild.className = 'cell'; host.firstChild.setAttribute('name', 'm'); other.body.lastChild.id = 'z'; }],
        \\    ['emptied', () => { host.textContent = ''; rows[1].replaceChildren(); xml.documentElement.replaceChildren(); }],
        \\    ['filled again', () => { host.innerHTML = '<b class="x a row" name=n></b><b></b><u class=cell></u>'; rows[1].innerHTML = '<u class=cell></u>'; }],
        \\  ]) {
        \\    change();
        \\    const wrong = compare(when);
        \\    if (wrong) return wrong;
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "a document in quirks mode compares classes with no case, and a root that moves to another document has that one's lists" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const frame = doc.body.appendChild(doc.createElement('iframe')), quirks = frame.contentDocument;
        \\  quirks.open(); quirks.write('<body><p class=Foo>1<p class=foo>2'); quirks.close();
        \\  if (quirks.compatMode !== 'BackCompat') return 'no quirks';
        \\  const all = quirks.getElementsByClassName('FOO');
        \\  if (all.length !== 2 || quirks.getElementsByClassName('foo') === all || quirks.getElementsByClassName('foo').length !== 2) return 'in quirks mode: ' + all.length;
        \\  const root = quirks.body.appendChild(quirks.createElement('div')); root.innerHTML = '<i class=Bar></i>';
        \\  const before = root.getElementsByClassName('BAR');
        \\  if (before.length !== 1) return 'before it moves';
        \\  doc.body.append(root);
        \\  // The list goes with its root, and compares as the root's document does now.
        \\  if (before.length !== 0 || root.getElementsByClassName('Bar').length !== 1 || root.getElementsByClassName('BAR').length !== 0) return 'after it moved: ' + before.length;
        \\  // A list by qualified name keeps the way it was made for (DOM 4.2.6 step 2).
        \\  const tags = root.getElementsByTagName('I');
        \\  if (tags.length !== 1) return 'in an HTML document';
        \\  new DOMParser().parseFromString('<r/>', 'application/xml').documentElement.append(root);
        \\  if (tags.length !== 1 || root.getElementsByTagName('I') === tags || root.getElementsByTagName('I').length !== 0) return 'in an XML document';
        \\  return 'ok';
        \\})()
    );
}

test "lists that are dropped are made again, and one that is kept stays, while thousands come and go" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk("globalThis.kept = rows.map((row, i) => i % 10 ? null : Object.assign(row.getElementsByClassName('cell'), { mine: i })); 'ok'");
    for (0..5) |_| {
        try fixture.expectOk(
            \\(() => {
            \\  for (let i = 0; i < 6000; i++) {
            \\    const row = rows[i % 200], list = i & 1 ? row.getElementsByClassName('cell') : row.getElementsByTagName(i % 7 ? 'u' : 's');
            \\    const want = i % 200 % 3 === 0 ? 0 : i & 1 || i % 7 ? 2 : 1;
            \\    if (list.length !== want) return i + ': ' + list.length + ' for ' + want;
            \\    doc.createElement('div').getElementsByClassName('c' + i);
            \\  }
            \\  return 'ok';
            \\})()
        );
        try fixture.collect();
        try fixture.expectOk("kept.every((list, i) => list === null || (list === rows[i].getElementsByClassName('cell') && list.mine === i && list.length === (i % 3 ? 2 : 0))) ? 'ok' : 'another list'");
    }
}

test "an argument that is no string, no class at all, and a receiver that is none" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const thrown = (f) => { try { f(); return 'nothing'; } catch (e) { return e.constructor === TypeError ? 'TypeError' : String(e); } };
        \\  for (const name of ['getElementsByTagName', 'getElementsByClassName']) {
        \\    if (thrown(() => host[name]()) !== 'TypeError' || thrown(() => host[name](Symbol())) !== 'TypeError') return name + ': its argument';
        \\    if (thrown(() => Element.prototype[name].call(doc, 'b')) !== 'TypeError' || thrown(() => Document.prototype[name].call({}, 'b')) !== 'TypeError') return name + ': its receiver';
        \\    let asked = 0;
        \\    host[name]({ toString() { asked++; return 'b'; } });
        \\    if (asked !== 1) return name + ': an object';
        \\    if (host[name](null) !== host[name]('null') || host[name](1) !== host[name]('1')) return name + ': null and 1';
        \\  }
        \\  for (const none of ['', ' ', '\t\n\f\r ']) if (host.getElementsByClassName(none).length !== 0 || doc.getElementsByClassName(none).length !== 0) return 'no class';
        \\  if (host.getElementsByClassName('\u00a0').length !== 0) return 'a space that is none';
        \\  return 'ok';
        \\})()
    );
}

test "a list is of the realm of its root, and an isolated world has its own wrapper of it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const frame = doc.body.appendChild(doc.createElement('iframe')), inside = frame.contentDocument, theirs = frame.contentWindow;
        \\  inside.body.innerHTML = '<b class=x></b><b class=x></b>';
        \\  for (let i = 0; i < 3; i++) for (const ask of [Document.prototype.getElementsByTagName, theirs.Document.prototype.getElementsByTagName]) {
        \\    const list = ask.call(inside, 'b');
        \\    if (list.length !== 2 || !(list instanceof theirs.HTMLCollection)) return 'of the frame';
        \\    if (!(ask.call(doc, 'b') instanceof HTMLCollection)) return 'of the page';
        \\  }
        \\  const list = inside.body.getElementsByClassName('x');
        \\  frame.remove();
        \\  return list.length === 2 && inside.getElementsByTagName('b').length === 2 ? 'ok' : 'after the frame went';
        \\})()
    );
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__sel667_by_argument__", false);
    try fixture.expectOk("globalThis.mine = doc.getElementsByClassName('x'); mine.mark = 1; 'ok'");
    try Fixture.expectOkIn(world,
        \\(() => { for (let i = 0; i < 3; i++) { const list = document.getElementsByClassName('x'); if (!(list instanceof HTMLCollection) || list.mark !== undefined || list.length !== 3 || document.body.getElementsByTagName('i').length !== 1) return i + ': ' + list.length; } return 'ok'; })()
    );
}

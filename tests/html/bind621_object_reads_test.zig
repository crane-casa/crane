//! Lane bind621 (GitHub #621): what a page reads of the parts of a tree beside its elements, of a range, a control's selection, a request,
//! an answer and a file is answered from the object by the binding itself.
//!
//! `input.selectionStart` was 2,011 instructions and Chrome's 110: the value was copied to be measured. `request.method` was 1,555 (334),
//! `attr.value` 1,045 (298), `node.baseURI` 1,411 (233), `node.isEqualNode(other)` 964 (449), `response.ok` 415 (27).
//!
//! - each read is answered once, outside the DOM-algorithm bracket;
//! - the answers are the standards' after every change: rules in the page's own script, checked in Chrome 160 too.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\document.body.insertAdjacentHTML('beforeend', `<input id=field value="typed text"><textarea id=lines>more text</textarea><select id=one><option>1<option>2</select><p id=par class=x>a<b>c</b></p><p id=twin class=x>a<b>c</b></p><div id=host></div>`);
    \\for (const id of ['field', 'lines', 'one', 'par', 'twin', 'host']) globalThis[id] = document.getElementById(id);
    \\field.setSelectionRange(2, 5); lines.setSelectionRange(1, 3); globalThis.options = one.options;
    \\globalThis.root = host.attachShadow({ mode: 'open' }); globalThis.same = par.cloneNode(true);
    \\globalThis.attr = par.getAttributeNode('class'); globalThis.loose2 = document.createAttribute('data-x'); loose2.value = 'v';
    \\globalThis.range = document.createRange(); range.setStart(par, 0); range.setEnd(par, 2); globalThis.fixed = new StaticRange({ startContainer: par, startOffset: 1, endContainer: par, endOffset: 1 });
    \\globalThis.pic = document.createElement('img'); globalThis.ask = new Request('http://bind621.test/a#b', { method: 'PUT', body: 'x', cache: 'no-store', credentials: 'omit', redirect: 'manual', referrerPolicy: 'origin', keepalive: true });
    \\globalThis.said = new Response('x', { status: 201, statusText: 'Made' }); globalThis.none2 = new Response(null, { status: 404 });
    \\globalThis.blob = new Blob(['abc'], { type: 'Text/Plain' }); globalThis.file = new File(['abcd'], 'f.txt', { lastModified: 5 }); globalThis.big = new File([], 'g', { lastModified: 1.7e12 });
    \\// A collection is filled at the first read after a change.
    \\options.length === 2 ? 'ok' : 'no options'
;

const reads = [_][]const u8{
    "if (field.selectionStart === 2) k++;",
    "if (field.selectionEnd === 5) k++;",
    "if (lines.selectionStart === 1) k++;",
    "if (lines.selectionEnd === 3) k++;",
    "if (lines.textLength === 9) k++;",
    "if (options.length === 2) k++;",
    "if (root.host === host) k++;",
    "if (root.mode === 'open') k++;",
    "if (attr.value === 'x') k++;",
    "if (attr.name === 'class') k++;",
    "if (attr.localName === 'class') k++;",
    "if (attr.namespaceURI === null) k++;",
    "if (attr.prefix === null) k++;",
    "if (attr.ownerElement === par) k++;",
    "if (loose2.value === 'v') k++;",
    "if (loose2.ownerElement === null) k++;",
    "if (range.startContainer === par) k++;",
    "if (range.startOffset === 0) k++;",
    "if (range.endContainer === par) k++;",
    "if (range.endOffset === 2) k++;",
    "if (!range.collapsed) k++;",
    "if (fixed.startOffset === 1) k++;",
    "if (fixed.collapsed) k++;",
    "if (par.baseURI === document.URL) k++;",
    "if (document.baseURI === document.URL) k++;",
    "if (par.isEqualNode(same)) k++;",
    "if (!par.isEqualNode(twin)) k++;",
    "if (!par.isEqualNode(null)) k++;",
    "if (pic.complete) k++;",
    "if (pic.currentSrc === '') k++;",
    "if (ask.method === 'PUT') k++;",
    "if (ask.url === 'http://bind621.test/a#b') k++;",
    "if (ask.mode === 'cors') k++;",
    "if (ask.cache === 'no-store') k++;",
    "if (ask.credentials === 'omit') k++;",
    "if (ask.redirect === 'manual') k++;",
    "if (ask.destination === '') k++;",
    "if (ask.referrer === 'about:client') k++;",
    "if (ask.referrerPolicy === 'origin') k++;",
    "if (ask.integrity === '') k++;",
    "if (ask.keepalive) k++;",
    "if (said.ok) k++;",
    "if (!none2.ok) k++;",
    "if (said.status === 201) k++;",
    "if (said.statusText === 'Made') k++;",
    "if (said.type === 'default') k++;",
    "if (said.url === '') k++;",
    "if (!said.redirected) k++;",
    "if (blob.size === 3) k++;",
    "if (blob.type === 'text/plain') k++;",
    "if (file.size === 4) k++;",
    "if (file.name === 'f.txt') k++;",
    "if (file.lastModified === 5) k++;",
    "if (big.lastModified === 1.7e12) k++;",
};

test "each read of an attribute, a range, a selection, a request, an answer or a file is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (reads) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        // What a loop reads of the document itself is a direct member too.
        try testing.expectEqual(direct + @as(i64, if (std.mem.indexOf(u8, body, "document.URL") != null) 200 else 100), try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

test "two trees are equal when their nodes, names, attributes and texts are, in whatever order the attributes come" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], of = (html) => { const t = document.createElement('div'); t.innerHTML = html; return t; };
        \\  const same = (what, a, b, want) => { for (let i = 0; i < 2; i++) if (a.isEqualNode(b) !== want || b.isEqualNode(a) !== want) bad.push(what); };
        \\  const both = (what, a, b, want) => { const x = of(a), y = of(b); same(what, x, y, want); same(what + ', of a parsed document', x, new DOMParser().parseFromString('<div>' + b + '</div>', 'text/html').body.firstChild, want); };
        \\  both('empty', '', '', true); both('one text', 'a', 'a', true); both('another text', 'a', 'b', false); both('more', '<p>a</p>', '<p>a</p><p></p>', false); both('deeper', '<p><i><b>x</b></i>y</p>z', '<p><i><b>x</b></i>y</p>z', true);
        \\  both('deeper, one text apart', '<p><i><b>x</b></i>y</p>', '<p><i><b>w</b></i>y</p>', false); both('a child less below', '<p><i></i></p>', '<p></p>', false); both('order of children', '<i></i><b></b>', '<b></b><i></i>', false);
        \\  both('attributes', '<p a=1 b=2 c=3></p>', '<p a=1 b=2 c=3></p>', true); both('their order', '<p a=1 b=2 c=3></p>', '<p c=3 a=1 b=2></p>', true); both('one value', '<p a=1 b=2></p>', '<p a=1 b=3></p>', false);
        \\  both('one name', '<p a=1 b=2></p>', '<p a=1 c=2></p>', false); both('one more', '<p a=1></p>', '<p a=1 b=2></p>', false); both('an empty one', '<p a></p>', '<p a=""></p>', true); both('names swapped', '<p a=1 b=2></p>', '<p a=2 b=1></p>', false);
        \\  both('a comment', '<!--a-->', '<!--a-->', true); both('another comment', '<!--a-->', '<!--b-->', false); both('a comment and a text', '<!--a-->', 'a', false); both('case', '<P A=1></P>', '<p a=1></p>', true);
        \\  both('svg', '<svg viewBox="0 0 1 1"><a xlink:href="#x"/></svg>', '<svg viewBox="0 0 1 1"><a xlink:href="#x"/></svg>', true); both('svg and html', '<svg></svg>', '<x></x>', false);
        \\  // Of the attributes' names their namespace and local name count, of the element's its prefix too.
        \\  const ns = 'urn:n', e = (q) => document.createElementNS(ns, q), a = e('p:e'), b = e('p:e'); same('one prefix', a, b, true); same('another prefix', a, e('q:e'), false); same('no prefix', a, e('e'), false); same('another namespace', a, document.createElementNS('urn:m', 'p:e'), false);
        \\  a.setAttributeNS(ns, 'p:at', '1'); b.setAttributeNS(ns, 'q:at', '1'); same("an attribute's prefix", a, b, true); b.setAttributeNS(ns, 'q:at', '2'); same("and its value", a, b, false); b.removeAttributeNS(ns, 'at'); b.setAttribute('at', '1'); same('and its namespace', a, b, false);
        \\  const d = document.implementation, dt = (n, p, s) => d.createDocumentType(n, p, s); same('doctypes', dt('a', 'b', 'c'), dt('a', 'b', 'c'), true); same('a public ID', dt('a', 'b', 'c'), dt('a', 'x', 'c'), false);
        \\  const pi = (t, x) => document.createProcessingInstruction(t, x); same('instructions', pi('t', 'x'), pi('t', 'x'), true); same('a target', pi('t', 'x'), pi('u', 'x'), false); same('its data', pi('t', 'x'), pi('t', 'y'), false);
        \\  const at = (n, v) => { const x = document.createAttribute(n); x.value = v; return x; }; same('attribute nodes', at('a', '1'), at('a', '1'), true); same('their values', at('a', '1'), at('a', '2'), false); same('their names', at('a', '1'), at('b', '1'), false);
        \\  const f = (h) => { const t = document.createElement('template'); t.innerHTML = h; return t.content; }; same('fragments', f('<i>x</i>y'), f('<i>x</i>y'), true); same('a fragment and an element', f(''), of(''), false);
        \\  same('documents', d.createHTMLDocument('t'), d.createHTMLDocument('t'), true); same('and titles', d.createHTMLDocument('t'), d.createHTMLDocument('u'), false);
        \\  const tree = of('<ul><li class=a>1<li class=b>2</ul>'), copy = tree.cloneNode(true); same('a clone', tree, copy, true); copy.querySelector('.b').firstChild.data = '3'; same('a changed clone', tree, copy, false); copy.querySelector('.b').firstChild.data = '2'; same('changed back', tree, copy, true);
        \\  copy.querySelector('.a').className = 'c'; same('a class', tree, copy, false); copy.querySelector('.c').className = 'a'; same('and back', tree, copy, true); let deep = '', end = ''; for (let i = 0; i < 300; i++) { deep += '<i>'; end += '</i>'; } both('a deep one', deep + 'x' + end, deep + 'x' + end, true);
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 8).join('; ');
        \\})()
    );
}

test "a node's base, an attribute's value and an image's state follow their document, their element and what is asked for" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], p = document.createElement('p'), is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\  document.body.append(p, 'x'); for (const n of [p, p.nextSibling, document, document.createAttribute('a')]) is('the base of a ' + n.nodeName, n.baseURI, document.URL);
        \\  const base = document.createElement('base'); base.href = 'http://other.test/d/'; document.head.append(base); is('with a base', p.baseURI, 'http://other.test/d/'); is('and the document', document.baseURI, 'http://other.test/d/');
        \\  const far = document.implementation.createHTMLDocument(''); far.body.append(p); is('in another document', p.baseURI, far.baseURI); document.body.append(p); is('back', p.baseURI, 'http://other.test/d/'); base.remove(); is('without the base', p.baseURI, document.URL);
        \\  p.setAttribute('title', 'one'); const a = p.getAttributeNode('title'); is('its value', a.value, 'one'); p.title = 'two'; is('changed by its element', a.value, 'two'); a.value = 'three'; is('by itself', p.title + a.value + a.nodeValue + a.textContent, 'threethreethreethree');
        \\  p.removeAttribute('title'); is('taken off', a.value + ' ' + a.ownerElement, 'three null'); a.value = 'four'; is('alone', a.value, 'four'); document.body.setAttributeNode(a); is('on another', a.value + ' ' + a.ownerElement.localName + ' ' + document.body.title, 'four body four');
        \\  p.setAttributeNS('urn:n', 'q:local', 'v'); const q = p.attributes[0]; is('with a prefix', [q.name, q.localName, q.prefix, q.namespaceURI, q.value].join(), 'q:local,local,q,urn:n,v');
        \\  const img = new Image(); is('no source', img.complete, true); img.srcset = ''; is('an empty source set', typeof img.complete, 'boolean'); img.removeAttribute('srcset'); img.src = ''; is('an empty source', img.complete, true); img.removeAttribute('src'); is('none again', img.complete, true); is('its URL', img.currentSrc, '');
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 8).join('; ');
        \\})()
    );
}

test "a control's selection is within its value, and null where its type has none" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, e, start, end) => { for (let i = 0; i < 2; i++) if (e.selectionStart !== start || e.selectionEnd !== end) bad.push(what + ': ' + e.selectionStart + '-' + e.selectionEnd); };
        \\  for (const e of [document.createElement('input'), document.createElement('textarea')]) {
        \\    document.body.append(e); is('new', e, 0, 0); e.value = 'a\u00e9\u{1f600}bc'; is('at the end of a value set', e, 6, 6); e.setSelectionRange(1, 4); is('a range', e, 1, 4); e.value = 'ab'; is('a shorter value', e, 2, 2);
        \\    e.value = 'abcdef'; e.setSelectionRange(1, 99); is('past the end', e, 1, 6); e.selectionStart = 3; is('its start set', e, 3, 6); e.selectionEnd = 2; is('its end set before', e, 2, 2); e.select(); is('all', e, 0, 6); e.value = ''; is('emptied', e, 0, 0);
        \\  }
        \\  const lines = document.createElement('textarea'); lines.value = 'a\r\nb\rc'; if (lines.textLength !== 5 || lines.value !== 'a\nb\nc') bad.push('its length: ' + lines.textLength); lines.defaultValue = '\u{1f600}'; if (document.createElement('textarea').textLength !== 0) bad.push('an empty one');
        \\  const input = document.createElement('input'); input.value = 'text'; for (const type of ['checkbox', 'number', 'email', 'date', 'file']) { input.type = type; is(type, input, null, null); } input.type = 'search'; if (typeof input.selectionStart !== 'number') bad.push('search');
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 8).join('; ');
        \\})()
    );
}

test "a request, an answer and a file say what they were made with" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); }, url = 'http://bind621.test/';
        \\  const plain = new Request(url + 'x y?q'); is('plain', [plain.method, plain.url, plain.mode, plain.credentials, plain.cache, plain.redirect, plain.referrer, plain.referrerPolicy, plain.integrity, plain.keepalive, plain.destination].join(), 'GET,' + url + 'x%20y?q,cors,same-origin,default,follow,about:client,,,false,');
        \\  for (const [given, method] of [['get', 'GET'], ['post', 'POST'], ['patch', 'patch'], ['M-SEARCH', 'M-SEARCH']]) is('method ' + given, new Request(url, { method: given }).method, method);
        \\  for (const mode of ['cors', 'no-cors', 'same-origin']) is('mode', new Request(document.URL, { mode }).mode, mode); is('no referrer', new Request(url, { referrer: '' }).referrer, ''); is('integrity', new Request(url, { integrity: 'sha256-x' }).integrity, 'sha256-x');
        \\  const copy = new Request(new Request(url, { method: 'DELETE', cache: 'reload' }), { credentials: 'include' }); is('a copy', [copy.method, copy.cache, copy.credentials].join(), 'DELETE,reload,include');
        \\  for (const status of [200, 204, 299, 300, 404, 599]) { const r = new Response(null, { status }); is('ok of ' + status, r.ok, status < 300); is('status', r.status, status); }
        \\  is('a status text', new Response('', { statusText: 'a b' }).statusText, 'a b'); is('of other bytes', new Response('', { statusText: '\u00e9\u00ff' }).statusText, '\u00e9\u00ff'); is('none', new Response('').statusText, '');
        \\  const error = Response.error(); is('an error', [error.type, error.status, error.ok, error.statusText, error.url].join(), 'error,0,false,,'); is('a redirect', Response.redirect(url, 302).status, 302);
        \\  is('a type', new Blob([], { type: 'A/B' }).type, 'a/b'); is('a type that is none', new Blob([], { type: 'a\u00e9' }).type, ''); is('a size', new Blob(['\u00e9', new Uint8Array(5), new Blob(['x'])]).size, 8); is('a slice', new Blob(['abcdef']).slice(1, 3).size, 2);
        \\  const f = new File(['x'], '\u00e9/a.txt', { type: 'x/y', lastModified: -1 }); is('a file', [f.name, f.size, f.type, f.lastModified, f.webkitRelativePath].join(), '\u00e9/a.txt,1,x/y,-1,');
        \\  // wall-clock: lower bound: a file made now is not older than a reading of the clock before it.
        \\  const before = Date.now(); is('made now', new File([], 'n').lastModified >= before, true);
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 8).join('; ');
        \\})()
    );
}

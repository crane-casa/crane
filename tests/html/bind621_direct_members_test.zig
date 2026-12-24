//! Lane bind621 (GitHub #621): a DOM member that only reads its node -
//! `nodeType`, `firstChild`, `hasChildNodes()`, `contains(other)`,
//! `document.body` - is answered from the node (engines/v8 direct_members.zig;
//! the list is codegen's, src/webidl/codegen/direct_members.zig).
//!
//! The direct path only skips work, so the first tests count that it engaged,
//! and that it did not where it must not (docs/lessons/testing-a-fast-reject-
//! that-only-skips-work-needs-a-test-that-it-engaged.md): the adapter's Debug
//! read-path counter `direct_member_calls`, one per call it answered. A direct
//! member makes no handle, runs nothing and frees nothing, so it is outside the
//! DOM-algorithm bracket: `bindingEntries` does not move. The rest pin the
//! answers, in every build: each member against an oracle that is not one of
//! them, over every kind of node; the TypeErrors and their realm; an isolated
//! world's.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Every direct member of a node, one call each: each is one count. (Those of
/// an object that is no node: bind621_object_members_test.zig.)
const direct_members = [_][]const u8{
    "if (el.nodeType === 1) k++;",
    "if (el.isConnected) k++;",
    "if (el.ownerDocument === doc) k++;",
    "if (doc.ownerDocument === null) k++;",
    "if (el.parentNode !== null) k++;",
    "if (el.parentElement !== null) k++;",
    "if (el.firstChild === span) k++;",
    "if (el.lastChild !== null) k++;",
    "if (el.previousSibling !== null) k++;",
    "if (el.nextSibling !== null) k++;",
    "if (el.hasChildNodes()) k++;",
    "if (el.isSameNode(el)) k++;",
    "if (!el.isSameNode(null)) k++;",
    "if (el.contains(span)) k++;",
    "if (!span.contains(el)) k++;",
    "if (!el.contains(null)) k++;",
    "if (!el.contains(undefined)) k++;",
    "if (el.firstElementChild === span) k++;",
    "if (el.lastElementChild !== null) k++;",
    "if (el.childElementCount === 2) k++;",
    "if (el.previousElementSibling !== null) k++;",
    "if (el.nextElementSibling !== null) k++;",
    "if (doc.documentElement !== null) k++;",
    "if (doc.head !== null) k++;",
    "if (doc.body !== null) k++;",
    // Those that take or return a text (string_caches.zig).
    "if (el.id === 'a') k++;",
    "if (el.className === 'x') k++;",
    "if (el.slot === '') k++;",
    "if (span.id === '') k++;",
    "if (el.localName === 'div') k++;",
    "if (el.tagName === 'DIV') k++;",
    "if (el.getAttribute('id') === 'a') k++;",
    "if (el.getAttribute('none') === null) k++;",
    "if (el.getAttribute('') === null) k++;",
    "if (el.hasAttribute('class')) k++;",
    "if (!el.hasAttribute('none')) k++;",
    "if (span.textContent === 'one') k++;",
    "if (el.removeAttribute('none') === undefined) k++;",
    "if (span.removeAttribute('') === undefined) k++;",
    "if (el.matches('*')) k++;",
    "if (el.matches('#a.x > :first-child, div')) k++;",
    "if (!span.matches('b')) k++;",
    "if (span.closest('.x') === el) k++;",
    "if (span.closest('.none') === null) k++;",
    "if (el.querySelector('span') === span) k++;",
    "if (el.querySelector('.none') === null) k++;",
    "if (doc.querySelector('.x > :first-child') === span) k++;",
    "if (doc.querySelector('#a span') === span) k++;",
    "if (doc.getElementById('a') === el) k++;",
    "if (doc.getElementById('none') === null) k++;",
    "if (doc.getElementById('') === null) k++;",
    // Longer ones than the table of short texts holds (lane sel667 round 6).
    "if (el.getAttribute('a-name-of-more-than-thirty-two-bytes') === null) k++;",
    "if (doc.getElementById('an-id-of-more-than-thirty-two-bytes-in-all') === null) k++;",
    "if (el.matches('div.x:not(.a-class-of-many-bytes):not(.another)')) k++;",
    // A new String each time, and its text is found or read each time.
    "if (el.getAttribute('i' + 'd'.slice(0, 1 + i % 1)) === 'a') k++;",
};

test "each read or call of a direct member is answered from the node, once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (direct_members) |body| {
        const direct = try fixture.counter("direct_member_calls");
        const lean = try fixture.counter("lean_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        errdefer std.debug.print("member: {s}\n", .{body});
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(@as(i64, 0), try fixture.counter("lean_member_calls") - lean);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
}

/// Calls the direct path must leave to the generic callback: a receiver or an
/// argument that is no node's own wrapper, a receiver that does not implement
/// the member's interface, a call with too few arguments - each a TypeError -
/// and members that are not direct.
const generic_calls = [_][]const u8{
    "try { get(Node.prototype, 'nodeType').call({}); } catch (e) { k++; }",
    "try { get(Node.prototype, 'firstChild').call(new EventTarget()); } catch (e) { k++; }",
    "try { get(Node.prototype, 'parentNode').call(new Proxy(el, {})); } catch (e) { k++; }",
    "try { get(Node.prototype, 'parentNode').call({ 0: 1, a: 2 }); } catch (e) { k++; }",
    "try { get(Element.prototype, 'firstElementChild').call(doc); } catch (e) { k++; }",
    "try { get(Element.prototype, 'nextElementSibling').call(text); } catch (e) { k++; }",
    "try { get(Document.prototype, 'body').call(el); } catch (e) { k++; }",
    "try { Node.prototype.hasChildNodes.call({}); } catch (e) { k++; }",
    "try { el.contains(); } catch (e) { k++; }",
    "try { el.contains({}); } catch (e) { k++; }",
    "try { el.contains(7); } catch (e) { k++; }",
    "try { el.contains(new Proxy(span, {})); } catch (e) { k++; }",
    "try { el.isSameNode('x'); } catch (e) { k++; }",
    "if (el.textContent === 'onetwothree') k++;",
    // A name to lowercase, a text the table does not keep, an argument to convert, one that is missing.
    "if (el.getAttribute('ID') === 'a') k++;",
    "if (el.hasAttribute('CLASS')) k++;",
    "if (el.getAttribute('n'.repeat(257)) === null) k++;",
    "if (doc.getElementById('n'.repeat(257)) === null) k++;",
    "if (el.getAttribute(7) === null) k++;",
    "if (el.getAttribute(null) === null) k++;",
    "if (el.getAttribute({ toString() { return 'id'; } }) === 'a') k++;",
    "try { el.getAttribute(); } catch (e) { k++; }",
    "try { el.hasAttribute(Symbol()); } catch (e) { k++; }",
    // A name to lowercase, a text that is no selector. (An attribute that is there to remove, and one to set, are direct
    // where nothing is told of them: ins653_direct_writers_test.zig. So is what a page reads of the exception, its `name`.)
    "el.removeAttribute('NONE'); k++;",
    "try { el.removeAttribute(); } catch (e) { k++; }",
    "try { el.matches('::'); } catch (e) { if (e instanceof DOMException) k++; }",
    "try { el.closest(''); } catch (e) { if (e instanceof DOMException) k++; }",
    "try { el.querySelector('['); } catch (e) { if (e instanceof DOMException) k++; }",
    "try { el.querySelector(); } catch (e) { k++; }",
    "try { Element.prototype.querySelector.call(text, '*'); } catch (e) { k++; }",
    "try { Element.prototype.matches.call(text, '*'); } catch (e) { k++; }",
    "try { get(Element.prototype, 'id').call(text); } catch (e) { k++; }",
    "try { Element.prototype.getAttribute.call(doc, 'id'); } catch (e) { k++; }",
    "try { Document.prototype.getElementById.call(el, 'a'); } catch (e) { k++; }",
    // A plain DocumentFragment keeps no ID map.
    "if (loose.getElementById('in') === inner) k++;",
};

test "a call the direct path does not know never counts, and a direct member's own error is a TypeError" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // Finding the getters makes no direct call either.
    inline for (generic_calls) |body| {
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(body));
        testing.expectEqual(before, try fixture.counter("direct_member_calls")) catch |err| {
            std.debug.print("call: {s}\n", .{body});
            return err;
        };
    }
}

test "a result with no wrapper yet is given one by the same call, and is read from the node from then on" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.fresh = doc.createElement('div');
        \\fresh.innerHTML = '<i>x</i>';
        \\'ok'
    );
    const before = try fixture.counter("direct_member_calls");
    try fixture.expectOk("globalThis.kept = fresh.firstChild; String(kept) === '[object HTMLElement]' ? 'ok' : 'wrong'");
    try testing.expectEqual(before + 1, try fixture.counter("direct_member_calls"));
    try fixture.expectOk("fresh.firstChild === kept ? 'ok' : 'another wrapper'");
    try testing.expectEqual(before + 2, try fixture.counter("direct_member_calls"));
}

test "every direct member's answer is the tree's, for every kind of node" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The oracle is `childNodes` (a live list with an index of its own) and
    // `getRootNode` with an argument, which is no direct member's.
    try fixture.expectOk(
        \\const bad = [];
        \\const kinds = [[Element, 1], [Attr, 2], [CDATASection, 4], [Text, 3], [ProcessingInstruction, 7], [Comment, 8], [Document, 9], [DocumentType, 10], [DocumentFragment, 11]];
        \\const xml = new DOMParser().parseFromString('<?pi one?><!DOCTYPE r><r a="1"><![CDATA[cd]]>text<!--c--><x/><?pi two?><y><z/></y></r>', 'application/xml');
        \\const fragment = doc.createDocumentFragment();
        \\fragment.append('t', doc.createElement('u'), doc.createComment('c'));
        \\const host = doc.createElement('div');
        \\doc.body.append(host);
        \\const shadow = host.attachShadow({ mode: 'open' });
        \\shadow.innerHTML = 's<em>in</em><slot></slot>';
        \\const detached = doc.createElement('section');
        \\detached.innerHTML = '<h1>a</h1>b<h2><i></i></h2>';
        \\const template = doc.createElement('template');
        \\template.innerHTML = '<q>in the template</q>tail';
        \\const owners = new Map([[doc, doc], [xml, xml], [fragment, doc], [shadow, doc], [detached, doc], [template.content, template.content.firstChild.getRootNode().firstChild.ownerDocument]]);
        \\const same = (what, got, want) => { if (got !== want) bad.push(what + ': ' + String(got) + ' for ' + String(want)); };
        \\const element = (n) => n.nodeType === 1;
        \\const parents = new Map();
        \\const isIn = (n, above) => { for (let at = n; at; at = parents.get(at)) if (at === above) return true; return false; };
        \\let seen = 0;
        \\for (const root of [doc, xml, fragment, shadow, detached, template.content]) {
        \\  const all = [root];
        \\  for (const parent of all) {
        \\    seen++;
        \\    const children = [...parent.childNodes];
        \\    all.push(...children);
        \\    for (const child of children) parents.set(child, parent);
        \\    const name = parent.nodeName;
        \\    same(name + ' nodeType', parent.nodeType, kinds.find(([type]) => parent instanceof type)[1]);
        \\    same(name + ' firstChild', parent.firstChild, children[0] ?? null);
        \\    same(name + ' lastChild', parent.lastChild, children.at(-1) ?? null);
        \\    same(name + ' hasChildNodes', parent.hasChildNodes(), children.length > 0);
        \\    same(name + ' isConnected', parent.isConnected, [doc, xml].includes(parent.getRootNode({ composed: true })));
        \\    same(name + ' ownerDocument', parent.ownerDocument, parent.nodeType === 9 ? null : owners.get(root));
        \\    if ('children' in parent) {
        \\      same(name + ' firstElementChild', parent.firstElementChild, children.find(element) ?? null);
        \\      same(name + ' lastElementChild', parent.lastElementChild, children.findLast(element) ?? null);
        \\      same(name + ' childElementCount', parent.childElementCount, children.filter(element).length);
        \\    }
        \\    children.forEach((child, i) => {
        \\      const at = name + '/' + child.nodeName + '[' + i + ']';
        \\      same(at + ' parentNode', child.parentNode, parent);
        \\      same(at + ' parentElement', child.parentElement, parent.nodeType === 1 ? parent : null);
        \\      same(at + ' previousSibling', child.previousSibling, children[i - 1] ?? null);
        \\      same(at + ' nextSibling', child.nextSibling, children[i + 1] ?? null);
        \\      if ('nextElementSibling' in child) {
        \\        same(at + ' previousElementSibling', child.previousElementSibling, children.slice(0, i).findLast(element) ?? null);
        \\        same(at + ' nextElementSibling', child.nextElementSibling, children.slice(i + 1).find(element) ?? null);
        \\      }
        \\    });
        \\  }
        \\  same(root.nodeName + ' parentNode', root.parentNode, null);
        \\  same(root.nodeName + ' parentElement', root.parentElement, null);
        \\  same(root.nodeName + ' previousSibling', root.previousSibling, null);
        \\  same(root.nodeName + ' nextSibling', root.nextSibling, null);
        \\  for (const a of all) for (const b of all) {
        \\    same(a.nodeName + ' isSameNode ' + b.nodeName, a.isSameNode(b), a === b);
        \\    same(a.nodeName + ' contains ' + b.nodeName, a.contains(b), isIn(b, a));
        \\  }
        \\}
        \\// A tree's nodes are not in another's; a shadow tree's root is not its host's.
        \\same('doc contains a shadow node', doc.contains(shadow.firstChild), false);
        \\same('host contains its shadow root', host.contains(shadow), false);
        \\same('doc contains a detached node', doc.contains(detached), false);
        \\const attr = xml.documentElement.getAttributeNode('a');
        \\same('attr nodeType', attr.nodeType, 2);
        \\same('attr parentNode', attr.parentNode, null);
        \\same('attr ownerDocument', attr.ownerDocument, xml);
        \\same('attr hasChildNodes', attr.hasChildNodes(), false);
        \\same('attr isConnected', attr.isConnected, false);
        \\host.remove();
        \\same('a shadow node of a removed host', shadow.firstChild.isConnected, false);
        \\if (seen < 40) bad.push('only ' + seen + ' nodes');
        \\bad.length === 0 ? 'ok' : bad.slice(0, 12).join('; ')
    );
}

test "a text member's answer is the attribute list's, and a name record's, whatever changed" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The oracle is `attributes`, `getAttributeNS`, `nodeName` and `prefix`: none is a direct member. Every loop runs
    // twice, so the second answer comes from what the tables kept of the first.
    try fixture.expectOk(
        \\const bad = [];
        \\const same = (what, got, want) => { if (got !== want) bad.push(what + ': ' + String(got) + ' for ' + String(want)); };
        \\const xml = new DOMParser().parseFromString('<r id="root" a="1" b=""><p:q xmlns:p="urn:p" p:a="2" a="3" ID="up" id="low" class="c d"/><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1"/></r>', 'application/xml');
        \\const box = doc.createElement('div');
        \\doc.body.append(box);
        \\box.innerHTML = '<svg viewBox="0 0 2 2" id=s class="v w"><foreignObject id=f><b title=""></b></foreignObject></svg><math id="m"></math><input TYPE=text id="i-1">';
        \\const long = 'x'.repeat(33), edge = 'y'.repeat(32);
        \\const wide = box.appendChild(doc.createElement('u'));
        \\for (const [name, value] of [['id', '\\u00e9t\\u00e9'], ['class', '\\ud83d\\ude00 \\ud800'], ['long', long], ['edge', edge], ['data-\\u00e9', 'e'], [edge, 'by a name of 32'], ['empty', '']]) wide.setAttribute(name, value);
        \\const twice = box.appendChild(doc.createElement('b'));
        \\twice.setAttributeNS('urn:1', 'k:n', 'first'); twice.setAttributeNS('urn:2', 'k:n', 'second');
        \\const elements = () => [...xml.querySelectorAll('*'), ...doc.querySelectorAll('*')];
        \\const check = (when) => {
        \\  for (const element of elements()) {
        \\    const list = [...element.attributes], at = when + ' ' + element.nodeName + ' ';
        \\    const html = element.namespaceURI === 'http://www.w3.org/1999/xhtml' && element.ownerDocument === doc;
        \\    const lower = (name) => html ? name.replace(/[A-Z]/g, (c) => c.toLowerCase()) : name;
        \\    same(at + 'id', element.id, element.getAttributeNS(null, 'id') ?? '');
        \\    same(at + 'className', element.className.baseVal ?? element.className, element.getAttributeNS(null, 'class') ?? '');
        \\    same(at + 'tagName', element.tagName, element.nodeName);
        \\    same(at + 'localName', (element.prefix ? element.prefix + ':' : '') + (html ? element.localName.toUpperCase() : element.localName), element.nodeName);
        \\    for (const name of ['id', 'ID', 'a', 'p:a', 'class', 'viewBox', 'viewbox', 'title', 'none', '', 'k:n', 'long', edge, 'data-\\u00e9', 'empty', ...list.map((a) => a.name)]) {
        \\      const found = list.find((a) => a.name === lower(name));
        \\      same(at + 'getAttribute ' + name, element.getAttribute(name), found ? found.value : null);
        \\      same(at + 'hasAttribute ' + name, element.hasAttribute(name), found !== undefined);
        \\    }
        \\  }
        \\};
        \\check('first'); check('again');
        \\for (const element of elements()) { element.setAttribute('a', 'changed'); element.id = element.id + '\\u00e9'; element.setAttribute('class', 'x'); }
        \\check('changed');
        \\for (const element of elements()) { element.removeAttribute('id'); element.removeAttribute('class'); element.toggleAttribute('title'); element.toggleAttribute('a'); }
        \\check('removed');
        \\// An HTML element moved to an XML document is uppercased no more, and back.
        \\const moved = doc.createElement('em');
        \\same('made', moved.tagName, 'EM');
        \\xml.documentElement.append(moved);
        \\same('in XML', moved.tagName, 'em');
        \\doc.body.append(moved);
        \\same('back', moved.tagName, 'EM');
        \\bad.length === 0 ? 'ok' : bad.slice(0, 12).join('; ')
    );
}

test "getElementById is the first element in tree order with the ID, through every change" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The oracle walks `querySelectorAll('*')`, a static list.
    try fixture.expectOk(
        \\const bad = [];
        \\const box = doc.body.appendChild(doc.createElement('div'));
        \\const host = box.appendChild(doc.createElement('div'));
        \\const shadow = host.attachShadow({ mode: 'open' });
        \\const ids = ['a', 'b', 'c', 'in', '\\u00e9', 'an-id-of-more-than-thirty-two-bytes-in-all', ' ', 'A'];
        \\const check = (when) => {
        \\  for (let again = 0; again < 3; again++) for (const root of [doc, shadow, loose]) for (const id of ids) {
        \\    const want = [...root.querySelectorAll('*')].find((e) => e.getAttributeNS(null, 'id') === id) ?? null;
        \\    const got = root.getElementById(id);
        \\    if (got !== want) bad.push(when + ': ' + root.nodeName + ' ' + id);
        \\  }
        \\  for (const root of [doc, shadow, loose]) if (root.getElementById('') !== null) bad.push(when + ': the empty string');
        \\};
        \\const make = (id, name = 'i') => { const e = doc.createElement(name); e.setAttribute('id', id); return e; };
        \\check('at first');
        \\for (const id of ids) { box.append(make(id)); shadow.append(make(id)); }
        \\check('appended');
        \\for (const id of ids) { box.prepend(make(id, 'b')); shadow.prepend(make(id, 'b')); }
        \\check('another before');
        \\for (const e of [...box.querySelectorAll('b')]) e.remove();
        \\check('the first removed');
        \\for (const e of [...box.querySelectorAll('i')]) e.id = 'b';
        \\check('renamed');
        \\shadow.innerHTML = '<p id=c></p><p id=c></p>';
        \\check('replaced');
        \\loose.append(make('c')); loose.firstChild.id = 'a';
        \\check('a fragment');
        \\box.setAttribute('id', ''); box.remove();
        \\check('gone');
        \\bad.length === 0 ? 'ok' : bad.slice(0, 12).join('; ')
    );
}

test "document.documentElement, head and body follow HTML 3.1.3 and DOM 4.5 in every shape of document" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const bad = [];
        \\const same = (what, got, want) => { if (got !== want) bad.push(what + ': ' + String(got) + ' for ' + String(want)); };
        \\const html = 'http://www.w3.org/1999/xhtml';
        \\const make = (ns, root) => document.implementation.createDocument(ns, root);
        \\const empty = document.implementation.createDocument(null, null);
        \\same('empty root', empty.documentElement, null);
        \\same('empty head', empty.head, null);
        \\same('empty body', empty.body, null);
        \\empty.append(empty.createComment('c'), empty.createElementNS(null, 'r'));
        \\same('root after a comment', empty.documentElement, empty.lastChild);
        \\// The html element: HTML's namespace and name, both.
        \\const other = make('urn:x', 'html');
        \\other.documentElement.append(other.createElementNS(html, 'head'), other.createElementNS(html, 'body'));
        \\same('head of another namespace\'s html', other.head, null);
        \\same('body of another namespace\'s html', other.body, null);
        \\const d = make(html, 'html');
        \\const root = d.documentElement;
        \\same('no head', d.head, null);
        \\same('no body', d.body, null);
        \\const svgBody = root.appendChild(d.createElementNS('http://www.w3.org/2000/svg', 'body'));
        \\const frameset = root.appendChild(d.createElementNS(html, 'frameset'));
        \\const body = root.appendChild(d.createElementNS(html, 'body'));
        \\const head = root.appendChild(d.createElementNS(html, 'head'));
        \\root.appendChild(d.createElementNS(html, 'head'));
        \\same('the first head', d.head, head);
        \\same('a frameset is the body element', d.body, frameset);
        \\frameset.remove();
        \\same('the first body', d.body, body);
        \\const inner = d.createElementNS(html, 'div');
        \\inner.append(body);
        \\root.append(inner);
        \\same('a body that is no child of the root', d.body, null);
        \\// The setter's own steps are untouched.
        \\const fresh = d.createElementNS(html, 'body');
        \\d.body = fresh;
        \\same('the body set', d.body, fresh);
        \\d.replaceChild(d.createElementNS(html, 'body'), root);
        \\same('a body root\'s body', d.body, null);
        \\same('a body root', d.documentElement.localName, 'body');
        \\bad.length === 0 ? 'ok' : bad.join('; ')
    );
}

test "a direct member's TypeError is made in its own realm, and another realm's member answers for this realm's node" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // WebIDL 3.7.6 and 3.7.7: "throw a TypeError" in the function's realm.
    try fixture.expectOk(
        \\const f = doc.createElement('iframe');
        \\doc.body.append(f);
        \\const w = f.contentWindow;
        \\const bad = [];
        \\const check = (what, type, fn) => { const why = throwsIn(type, fn); if (why) bad.push(what + ' ' + why); };
        \\check('other getter', w.TypeError, () => get(w.Node.prototype, 'firstChild').call({}));
        \\check('other operation', w.TypeError, () => w.Node.prototype.contains.call(el, {}));
        \\check('other operation, no argument', w.TypeError, () => w.Node.prototype.contains.call(el));
        \\check('this getter', TypeError, () => get(Node.prototype, 'firstChild').call(w));
        \\check('this operation', TypeError, () => el.contains(w));
        \\if (get(w.Node.prototype, 'firstChild').call(el) !== span) bad.push('cross-realm getter');
        \\if (get(w.Node.prototype, 'nodeType').call(doc) !== 9) bad.push('cross-realm nodeType');
        \\if (!w.Node.prototype.contains.call(el, span)) bad.push('cross-realm contains');
        \\if (get(w.Document.prototype, 'body').call(doc) !== doc.body) bad.push('cross-realm body');
        \\const p = f.contentDocument.body.appendChild(f.contentDocument.createElement('p'));
        \\if (get(Node.prototype, 'parentNode').call(p) !== f.contentDocument.body) bad.push('this getter on another realm\'s node');
        \\if (doc.contains(p)) bad.push('doc contains another document\'s node');
        \\// The realm whose window went on, its document kept by script.
        \\globalThis.gone = f.contentDocument;
        \\globalThis.goneNode = p;
        \\globalThis.goneGetter = get(w.Node.prototype, 'parentNode');
        \\globalThis.goneTypeError = w.TypeError;
        \\f.remove();
        \\bad.length === 0 ? 'ok' : bad.join('; ')
    );
    try fixture.collect();
    try fixture.expectOk(
        \\{
        \\const bad = [];
        \\if (goneNode.nodeType !== 1 || goneNode.ownerDocument !== gone || goneNode.parentNode !== gone.body) bad.push('the gone document\'s node');
        \\if (gone.body.parentNode !== gone.documentElement || !gone.contains(goneNode) || !goneNode.isConnected) bad.push('the gone document');
        \\if (goneGetter.call(span) !== el) bad.push('the gone realm\'s getter');
        \\const why = throwsIn(goneTypeError, () => goneGetter.call({}));
        \\if (why) bad.push('the gone realm\'s TypeError ' + why);
        \\bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
}

test "an isolated world's call is answered from the node too, with wrappers of the world's own" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("el.mark = 'page'; span.mark = 'page'; 'ok'");
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_world__", false);
    // The first round makes the wrappers: the generic callback's work, in every world.
    try Fixture.expectOkIn(world,
        \\globalThis.walk = (n) => {
        \\  const e = document.getElementById('a');
        \\  let k = 0;
        \\  for (let i = 0; i < n; i++) {
        \\    const child = e.firstChild;
        \\    k += e.nodeType + (child.mark === undefined && e.mark === undefined ? 1 : 0) + (e.contains(child) ? 1 : 0) + (child.parentNode === e ? 1 : 0) + (document.body.contains(e) ? 1 : 0);
        \\  }
        \\  return k === 5 * n ? 'ok' : 'k=' + k;
        \\};
        \\walk(1)
    );
    const before = if (counts) try fixture.counter("direct_member_calls") else 0;
    const entries = try fixture.bindingEntries();
    try Fixture.expectOkIn(world, "walk(100)");
    // getElementById once; firstChild, nodeType, contains, parentNode, body and contains a hundred times.
    if (counts) {
        try testing.expectEqual(before + 601, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
    // The page's own members are answered from the node with a world in its
    // Browser: a main-world wrapper's member gives main-world wrappers.
    try fixture.expectOk("el.firstChild === span && el.firstChild.mark === 'page' && el.contains(span) ? 'ok' : 'wrong'");
    if (counts) try testing.expectEqual(before + 601 + 3, try fixture.counter("direct_member_calls"));
}

/// What an isolated world reads of a node's objects, each read before by the world's own wrapper (`theirs`).
const world_objects = [_][]const u8{
    "if (theirs.e.childNodes === theirs.kids) k++;",
    "if (theirs.e.children === theirs.coll) k++;",
    "if (theirs.e.classList === theirs.classes) k++;",
    "if (theirs.kids[0] === theirs.first) k++;",
    "if (theirs.kids.item(0) === theirs.first) k++;",
    "if (theirs.kids[9] === undefined) k++;",
    "if (theirs.coll[1] === theirs.bold) k++;",
    "if (theirs.coll.item(1) === theirs.bold) k++;",
    "if (theirs.coll.bold === theirs.bold) k++;",
    "if (theirs.coll.namedItem('bold') === theirs.bold) k++;",
    "if (theirs.kids.length === 3) k++;",
    "if (theirs.bold.closest('.x') === theirs.e) k++;",
    "if (theirs.e.querySelector('b') === theirs.bold) k++;",
    "if (document.getElementById('bold') === theirs.bold) k++;",
    "if (theirs.bold.previousSibling.previousSibling === theirs.first) k++;",
    "if (theirs.controller.signal === theirs.signal) k++;",
};

test "a list, a name and a kept object are answered in an isolated world with wrappers of the world's own" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("el.lastChild.id = 'bold'; for (const o of [el, span, el.lastChild, el.childNodes, el.children, el.classList]) o.mark = 'page'; 'ok'");
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_lists__", false);
    try Fixture.expectOkIn(world,
        \\{
        \\const e = document.getElementById('a'), controller = new AbortController();
        \\globalThis.theirs = { e, kids: e.childNodes, coll: e.children, classes: e.classList, first: e.firstChild, middle: e.childNodes[1], bold: e.lastChild, controller, signal: controller.signal };
        \\Object.values(theirs).every((o) => o.mark === undefined) ? 'ok' : "the page's";
        \\}
    );
    inline for (world_objects) |body| {
        const direct = if (counts) try fixture.counter("direct_member_calls") else 0;
        const missed = if (counts) try fixture.counter("direct_named_misses") else 0;
        const entries = try fixture.bindingEntries();
        errdefer std.debug.print("read: {s}\n", .{body});
        try Fixture.expectOkIn(world, comptime loopOf(body));
        if (!counts) continue;
        const reads: i64 = if (std.mem.indexOf(u8, body, "previousSibling.previousSibling") != null) 200 else if (std.mem.indexOf(u8, body, "kids[9]") != null) 0 else 100;
        try testing.expectEqual(reads, try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(missed, try fixture.counter("direct_named_misses"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
    // After a collection of what nobody keeps, and a change the page made, each is the world's still.
    try fixture.expectOk("el.prepend(doc.createElement('u')); 'ok'");
    try fixture.collect();
    try Fixture.expectOkIn(world,
        \\{
        \\const bad = [], { e, kids, coll, first, bold } = theirs;
        \\for (let i = 0; i < 20; i++) {
        \\  if (kids[0].localName !== 'u' || kids[0].mark !== undefined || kids[0] !== e.firstChild || kids[1] !== first) bad.push('a node');
        \\  if (coll[0] !== e.firstChild || coll.bold !== bold || coll.none !== undefined || coll.length !== 3) bad.push('an element');
        \\  if (bold.parentNode !== e || e.childNodes !== kids || !e.contains(bold) || bold.contains(e)) bad.push('the tree');
        \\}
        \\bad.length === 0 ? 'ok' : [...new Set(bad)].join();
        \\}
    );
    try fixture.expectOk("el.childNodes[1] === span && el.childNodes[1].mark === 'page' && el.children.bold.mark === 'page' ? 'ok' : 'the world\\'s'");
}

test "an isolated world reads a frame's nodes with the wrappers it has of them, whichever realm a node is of" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("{ const f = doc.createElement('iframe'); f.id = 'f'; doc.body.append(f); const d = f.contentDocument; d.body.innerHTML = '<p id=p>x<i></i></p>'; d.body.mark = d.body.firstChild.mark = 'page'; } 'ok'");
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_frames__", false);
    try Fixture.expectOkIn(world,
        \\{
        \\const bad = [], f = document.getElementById('f'), d = f.contentDocument, own = document.getElementById('a');
        \\for (let i = 0; i < 50; i++) {
        \\  const p = d.body.firstChild;
        \\  if (p !== d.getElementById('p') || p.mark !== undefined || p.parentNode !== d.body || p.childNodes !== p.childNodes) bad.push('a node of the frame');
        \\  if (p.childNodes[1] !== p.lastChild || p.lastChild.parentNode !== p || p.ownerDocument !== d || !d.contains(p) || document.contains(p)) bad.push('its tree');
        \\  // Moved between the two documents, a node keeps the wrapper it has.
        \\  const moved = p.lastChild; own.append(moved);
        \\  if (own.lastChild !== moved || moved.parentNode !== own || moved.ownerDocument !== document) bad.push('a node moved here');
        \\  p.append(moved);
        \\  if (p.lastChild !== moved || moved.ownerDocument !== d) bad.push('and back');
        \\}
        \\bad.length === 0 ? 'ok' : [...new Set(bad)].join();
        \\}
    );
}

/// Members whose answer is no object, and neither is their argument, if they have one.
const every_worlds = [_][]const u8{
    "if (E.nodeType === 1) k++;",
    "if (E.isConnected) k++;",
    "if (E.hasChildNodes()) k++;",
    "if (E.childElementCount === 2) k++;",
    "if (E.id === 'a') k++;",
    "if (E.className === 'x') k++;",
    "if (E.tagName === 'DIV') k++;",
    "if (E.localName === 'div') k++;",
    "if (E.getAttribute('class') === 'x') k++;",
    "if (E.getAttribute('title') === null) k++;",
    "if (E.hasAttribute('id')) k++;",
    "if (E.matches('div.x')) k++;",
    "if (document.nodeType === 9) k++;",
};

test "a number, a boolean and a text of a node are read directly in an isolated world too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_every__", false);
    try Fixture.expectOkIn(world, "globalThis.E = document.getElementById('a'); 'ok'");
    inline for (every_worlds) |body| {
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        errdefer std.debug.print("read: {s}\n", .{body});
        try Fixture.expectOkIn(world, comptime loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
    // A member of the page's Node is the world's too: it reads the node, whichever world's wrapper it is called on.
    try fixture.expectOk("el.removeAttribute('class'); el.id = 'b'; 'ok'");
    try Fixture.expectOkIn(world, "E.id === 'b' && E.getAttribute('class') === null && !E.matches('.x') ? 'ok' : 'what the page changed'");
}

test "a member read from optimized code answers as it does from the interpreter, whatever its receiver" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The loop is hot enough for V8's optimizing compiler, which inlines the
    // call of an API function; the receivers change under it.
    try fixture.expectOk(
        \\const read = (n) => (n.nodeType << 8) + (n.isConnected ? 1 : 0) + (n.hasChildNodes() ? 2 : 0) + (n.firstChild === null ? 4 : 0) + (n.contains(n) ? 8 : 0);
        \\const nodes = [el, span, span.firstChild, doc, doc.doctype, doc.createElement('p'), doc.createComment('c')];
        \\const want = [256 + 11, 256 + 11, 768 + 13, 2304 + 11, 2560 + 13, 256 + 12, 2048 + 12];
        \\let wrong = 0;
        \\for (let i = 0; i < 60000; i++) if (read(nodes[i % 7]) !== want[i % 7]) wrong++;
        \\let thrown = 0;
        \\for (const other of [{}, new EventTarget(), 7]) try { Node.prototype.contains.call(other, el); } catch (e) { if (e instanceof TypeError) thrown++; }
        \\const proto = Object.create(el);
        \\try { proto.nodeType; } catch (e) { if (e instanceof TypeError) thrown++; }
        \\for (let i = 0; i < 20000; i++) if (read(nodes[i % 7]) !== want[i % 7]) wrong++;
        \\wrong === 0 && thrown === 4 ? 'ok' : 'wrong ' + wrong + ' thrown ' + thrown
    );
}

test "a node reached only through the tree is collected and wrapped again, and its members still answer" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.box = doc.createElement('div');
        \\box.innerHTML = '<ul><li>1</li><li>2</li><li>3</li></ul>';
        \\box.firstChild.firstChild.nextSibling.localName === 'li' ? 'ok' : 'wrong'
    );
    for (0..3) |_| {
        try fixture.collect();
        try fixture.expectOk(
            \\{
            \\const ul = box.firstChild;
            \\let text = '';
            \\for (let li = ul.firstChild; li !== null; li = li.nextSibling) text += li.firstChild.data;
            \\text === '123' && ul.lastChild.previousSibling.parentNode === ul && ul.childElementCount === 3 ? 'ok' : text;
            \\}
        );
    }
}

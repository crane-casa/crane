//! Lane bind621 (GitHub #621): V8 checks the receiver of a direct member before it calls it. The member's template has its
//! interface's template as its v8::Signature, as every member of Blink's has, so an object that was made from neither that
//! template nor an heir's is refused with the function's realm's TypeError, and the callback asks nothing of the object's
//! kind (engines/v8 interface.zig `signs_receivers`, direct_members.zig `Receiver`).
//!
//! The first test counts that no direct member asks, but for the operations of the second: an object with named properties has an
//! interceptor, and V8 checks a call on it each time. The rest are what a check that V8 makes once - for the object's map,
//! where it compiles the call - could get wrong, in every build: the objects it must take, however they came to be and
//! whatever was done to them, and the ones it must refuse, from code that was optimized for the others.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.controller = new AbortController();
    \\globalThis.signal = controller.signal;
    \\globalThis.kids = el.childNodes;
    \\globalThis.classes = el.classList;
    \\globalThis.coll = el.children;
    \\globalThis.attrs = el.attributes;
    \\globalThis.event = new CustomEvent('hello', { bubbles: true });
    \\// An heir of HTMLCollection, one of NodeList, and an element with an interceptor.
    \\globalThis.form = doc.createElement('form');
    \\form.innerHTML = '<select name=s><option>1</option></select><input type=radio name=r><input type=radio name=r>';
    \\doc.body.append(form);
    \\globalThis.controls = form.elements;
    \\globalThis.options = controls.s.options;
    \\globalThis.radios = controls.r;
    \\globalThis.made = [coll.length, controls.length, options.length, radios.length, event.type + event.type, form.childNodes, form.children];
    \\'ok'
;

/// One read or call of a direct member each.
const direct_members = [_][]const u8{
    "if (el.nodeType === 1) k++;",
    "if (doc.nodeType === 9) k++;",
    "if (form.nodeType === 1) k++;",
    "if (el.firstChild === span) k++;",
    "if (el.hasChildNodes()) k++;",
    "if (el.contains(span)) k++;",
    "if (el.id === 'a') k++;",
    "if (el.getAttribute('id') === 'a') k++;",
    "if (doc.body !== null) k++;",
    "if (doc.getElementById('a') === el) k++;",
    "if (!signal.aborted) k++;",
    "if (kids.length === 3) k++;",
    "if (kids.item(0) === span) k++;",
    "if (coll.length === 2) k++;",
    // An heir's object: HTMLFormControlsCollection's `length` is HTMLCollection's.
    "if (controls.length === 3) k++;",
    "if (attrs.length === 2) k++;",
    "if (classes.contains('x')) k++;",
    "if (event.type === 'hello') k++;",
    // [SameObject], kept by a node, by an element and by an object that is neither.
    "if (el.childNodes === kids) k++;",
    "if (form.childNodes === made[5]) k++;",
    "if (el.classList === classes) k++;",
    "if (el.children === coll) k++;",
    "if (controller.signal === signal) k++;",
};

test "no direct member asks what kind of object its receiver is" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (direct_members) |body| {
        const direct = try fixture.answeredAtOnce();
        const asked = try fixture.counter("receiver_type_checks");
        errdefer std.debug.print("member: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.answeredAtOnce() - direct);
        try testing.expectEqual(@as(i64, 0), try fixture.counter("receiver_type_checks") - asked);
    }
}

test "an operation of an object with named properties asks for itself: V8 would look at the object's templates at each call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    // Not an attribute map's, nor a node's children's: they have no native half, and say themselves what they are
    // (node650_kept_children_test.zig).
    try fixture.expectOk("globalThis.tagged = el.getElementsByTagName('*'); tagged.length > 0 ? 'ok' : 'none'");
    inline for (.{ "if (tagged.item(0) !== null) k++;", "if (options.item(0) !== null) k++;" }) |body| {
        const direct = try fixture.counter("direct_member_calls");
        const asked = try fixture.counter("receiver_type_checks");
        errdefer std.debug.print("member: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(@as(i64, 100), try fixture.counter("receiver_type_checks") - asked);
    }
}

/// What a node can be and still be its interface's: each is read by a getter, an operation and a [SameObject] attribute.
const every_receiver =
    \\globalThis.is = (what, node, name, kids) => {
    \\  if (node.nodeType !== 1) return what + ': nodeType ' + node.nodeType;
    \\  if (node.localName !== name) return what + ': localName ' + node.localName;
    \\  if (node.hasChildNodes() !== kids > 0) return what + ': hasChildNodes()';
    \\  if (node.childNodes.length !== kids) return what + ': childNodes ' + node.childNodes.length;
    \\  if (node.childNodes !== node.childNodes) return what + ': childNodes is another each time';
    \\  if (!node.contains(node)) return what + ': contains()';
    \\  return '';
    \\};
    \\globalThis.bad = [];
    \\globalThis.check = (...of) => { const why = is(...of); if (why) bad.push(why); };
    \\'ok'
;

test "a node is its interface's however it was made and whatever was done to it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(every_receiver);
    try fixture.expectOk(
        \\{
        \\const html = 'http://www.w3.org/1999/xhtml';
        \\// Script's class, by its constructor, by the parser, by createElement and by an upgrade.
        \\class Card extends HTMLElement { constructor() { super(); this.mark = 1; } }
        \\const early = doc.createElement('b621-card');
        \\doc.body.append(early);
        \\check('an undefined custom element', early, 'b621-card', 0);
        \\customElements.define('b621-card', Card);
        \\check('an upgraded one', early, 'b621-card', 0);
        \\check('one by its constructor', new Card(), 'b621-card', 0);
        \\check('one by createElement', doc.createElement('b621-card'), 'b621-card', 0);
        \\const host = doc.createElement('div');
        \\host.innerHTML = '<b621-card><i></i></b621-card><svg><g/></svg>';
        \\doc.body.append(host);
        \\check('one by the parser', host.firstChild, 'b621-card', 1);
        \\class Button extends HTMLButtonElement {}
        \\customElements.define('b621-button', Button, { extends: 'button' });
        \\check('a customized built-in element', new Button(), 'button', 0);
        \\// Constructed for another class of script's: its map is that class's own.
        \\class Wide extends Card {}
        \\check('a class constructed for its heir', Reflect.construct(HTMLElement, [], Card), 'b621-card', 0);
        \\check('an SVG element', host.lastChild, 'svg', 1);
        \\check('an unknown element', doc.createElementNS('http://example.test/', 'x'), 'x', 0);
        \\check('a clone', host.cloneNode(true), 'div', 2);
        \\// Changed by script: own properties, elements, a prototype of script's, none, frozen, a dictionary.
        \\const own = doc.createElement('p'); own.x = 1; own[7] = 2; own.append('t');
        \\check('one with own properties', own, 'p', 1);
        \\const many = doc.createElement('p'); for (let i = 0; i < 300; i++) many['p' + i] = i; delete many.p7;
        \\check('one that is a dictionary', many, 'p', 0);
        \\const frozen = Object.freeze(doc.createElement('p'));
        \\check('a frozen one', frozen, 'p', 0);
        \\const moved = doc.createElement('p');
        \\Object.setPrototypeOf(moved, Object.create(HTMLElement.prototype, { extra: { value: 1 } }));
        \\check('one with a prototype of script\'s', moved, 'p', 0);
        \\const bare = doc.createElement('p');
        \\Object.setPrototypeOf(bare, null);
        \\if (get(Node.prototype, 'nodeType').call(bare) !== 1 || !Node.prototype.contains.call(bare, bare)) bad.push('one with no prototype');
        \\// Another document's, and another realm's.
        \\const inert = new DOMParser().parseFromString('<p><i></i></p>', 'text/html');
        \\check('a parsed document\'s', inert.body.firstChild, 'p', 1);
        \\check('an adopted one', doc.adoptNode(inert.body.firstChild), 'p', 1);
        \\const template = doc.createElement('template'); template.innerHTML = '<p>1</p>';
        \\check('a template\'s', template.content.firstChild, 'p', 1);
        \\const f = doc.createElement('iframe'); doc.body.append(f);
        \\const w = f.contentWindow;
        \\const theirs = f.contentDocument.createElement('p');
        \\check('another realm\'s', theirs, 'p', 0);
        \\if (get(Node.prototype, 'nodeType').call(theirs) !== 1 || get(w.Node.prototype, 'nodeType').call(own) !== 1) bad.push('across realms');
        \\if (get(w.NodeList.prototype, 'length').call(own.childNodes) !== 1) bad.push('a list across realms');
        \\if (get(w.HTMLCollection.prototype, 'length').call(host.children) !== 2) bad.push('a collection across realms');
        \\check('adopted from another realm', doc.adoptNode(theirs), 'p', 0);
        \\}
        \\bad.length === 0 ? 'ok' : bad.join('; ')
    );
    try fixture.collect();
    try fixture.expectOk("bad.length === 0 && el.nodeType === 1 ? 'ok' : bad.join('; ')");
}

test "an isolated world's objects are their interfaces', and a function is called on either world's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_signed__", false);
    try Fixture.expectOkIn(world,
        \\(() => {
        \\  const e = document.getElementById('a'), signal = new AbortController().signal;
        \\  for (let i = 0; i < 100; i++) {
        \\    if (e.nodeType !== 1 || e.childNodes.length !== 3 || e.childNodes !== e.childNodes || e.id !== 'a') return 'its element';
        \\    if (signal.aborted || e.classList.contains('y') || e.children.length !== 2) return 'its objects';
        \\  }
        \\  try { Object.getOwnPropertyDescriptor(Node.prototype, 'nodeType').get.call({}); } catch (why) { return why instanceof TypeError ? 'ok' : 'threw ' + why; }
        \\  return 'no throw';
        \\})()
    );
    try fixture.expectOk("el.nodeType === 1 && el.childNodes === kids ? 'ok' : 'the page\\'s'");
}

/// Everything that is not a node, or not a list, or not a signal.
const strangers =
    \\globalThis.strangers = {
    \\  'an object': {}, 'an array': [1, 2], 'a function': () => {}, 'a number': 7, 'a string': 'node', 'a symbol': Symbol(),
    \\  'null': null, 'undefined': undefined, 'an indexed object': { 0: 1, a: 2 },
    \\  'a proxy of a node': new Proxy(el, {}), 'an object that inherits from a node': Object.create(el),
    \\  'the interface prototype object': Node.prototype, 'an interface object': Node, 'a plain EventTarget': new EventTarget(),
    \\  'a URL': new URL('http://x.test/'), 'a map': new Map(), 'a typed array': new Uint8Array(64),
    \\};
    \\'ok'
;

test "what is not the interface's is refused, by code that V8 optimized for what is" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(strangers);
    try fixture.expectOk(
        \\(() => {
        \\  const readers = {
        \\    nodeType: (o, f) => f.call(o), childNodes: (o, f) => f.call(o), contains: (o, f) => f.call(o, el),
        \\  };
        \\  const functions = { nodeType: get(Node.prototype, 'nodeType'), childNodes: get(Node.prototype, 'childNodes'), contains: Node.prototype.contains };
        \\  const nodes = [el, span, text, doc, inner, form];
        \\  for (const name in readers) {
        \\    const read = readers[name], f = functions[name];
        \\    const want = nodes.map((n) => read(n, f));
        \\    // One map first, then several.
        \\    for (let i = 0; i < 30000; i++) if (read(el, f) !== want[0]) return name + ' of one map';
        \\    for (let i = 0; i < 30000; i++) if (read(nodes[i % 6], f) !== want[i % 6]) return name + ' of several maps';
        \\    for (const what in strangers) {
        \\      for (let i = 0; i < 3; i++) {
        \\        const why = throwsIn(TypeError, () => read(strangers[what], f));
        \\        if (why) return name + ' of ' + what + ': ' + why;
        \\      }
        \\    }
        \\    for (let i = 0; i < 30000; i++) if (read(nodes[i % 6], f) !== want[i % 6]) return name + ' after the strangers';
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "an interface's member is not another's: a list's length, a collection's, a token list's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\(() => {
        \\  // Each interface's `length` takes its own objects and its heirs', and no other's.
        \\  const of = { NodeList: [kids, radios], HTMLCollection: [coll, options, controls], DOMTokenList: [classes], NamedNodeMap: [attrs] };
        \\  const read = (o, f) => f.call(o);
        \\  for (const own in of) {
        \\    const f = get(window[own].prototype, 'length');
        \\    for (let i = 0; i < 20000; i++) if (read(of[own][i % of[own].length], f) !== of[own][i % of[own].length].length) return own + ' of its own';
        \\    for (const other in of) if (other !== own) for (const o of of[other]) {
        \\      const why = throwsIn(TypeError, () => read(o, f));
        \\      if (why) return own + '.length of a ' + other + ': ' + why;
        \\    }
        \\  }
        \\  const element = get(Element.prototype, 'id');
        \\  for (const o of [text, doc, inner.parentNode]) if (throwsIn(TypeError, () => read(o, element))) return 'Element.id of a node that is no element';
        \\  return throwsIn(TypeError, () => read(el, get(Document.prototype, 'body'))) || 'ok';
        \\})()
    );
}

test "a severed wrapper's member is refused as it was: its object is gone, its template is not" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The realm's objects end with it; its wrappers, kept by script, are still made from their interfaces' templates.
    try fixture.expectOk(
        \\{
        \\const f = doc.createElement('iframe'); doc.body.append(f);
        \\const w = f.contentWindow;
        \\globalThis.theirSignal = new w.AbortController().signal;
        \\globalThis.theirList = f.contentDocument.querySelectorAll('*');
        \\globalThis.theirNode = f.contentDocument.body;
        \\globalThis.asBefore = [theirSignal.aborted, theirList.length, theirNode.nodeType];
        \\f.remove();
        \\}
        \\'ok'
    );
    try fixture.collect();
    // An answer or a TypeError, never a crash: what the generic callback says of an object whose realm is gone.
    try fixture.expectOk(
        \\(() => {
        \\  const reads = [() => theirSignal.aborted, () => theirList.length, () => theirNode.nodeType];
        \\  for (let i = 0; i < 200; i++) for (const [at, read] of reads.entries()) {
        \\    try { const answer = read(); if (answer !== asBefore[at]) return at + ' answered ' + answer; } catch (e) { if (e.name !== 'TypeError') return at + ' threw ' + e; }
        \\  }
        \\  return 'ok';
        \\})()
    );
}

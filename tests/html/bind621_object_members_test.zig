//! Lane bind621 (GitHub #621, #663): the direct members of the objects that
//! are no nodes - a signal's `aborted`, a list's `length`, an event's `target`
//! - and the [SameObject] attributes whose object is made: `el.childNodes`,
//! `controller.signal` (engines/v8 direct_members.zig, `objectReceiver` and
//! `answerKept`).
//!
//! As bind621_direct_members_test.zig: the first tests count that the path
//! engaged and that it did not where it must not (`direct_member_calls`, a
//! Debug build's counter), the rest pin the answers in every build. What is
//! new here is what a wrapper that is not a node's can be: one of an isolated
//! world, whose member may give a boolean but never the main world's wrapper;
//! one the collector took while its object lived; one of a realm that is gone.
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
    \\globalThis.list = document.querySelectorAll('p');
    \\globalThis.listed = [...list];
    \\globalThis.heir = Object.create(kids);
    \\globalThis.classes = el.classList;
    \\globalThis.bold = el.lastChild;
    \\globalThis.coll = el.children;
    \\globalThis.tags = el.getElementsByTagName('b');
    \\globalThis.attrs = el.attributes;
    \\globalThis.attr = attrs[1];
    \\globalThis.store = localStorage;
    \\store.clear(); store.setItem('user', 'ann'); store.setItem('getItem', 'hidden');
    \\globalThis.event = new CustomEvent('hello', { bubbles: true });
    \\el.dispatchEvent(event);
    \\globalThis.walker = document.createTreeWalker(el);
    \\globalThis.iterator = document.createNodeIterator(el);
    \\{
    \\  const observer = new MutationObserver(() => {});
    \\  observer.observe(el, { attributes: true });
    \\  el.setAttribute('data-seen', '');
    \\  globalThis.record = observer.takeRecords()[0];
    \\  observer.disconnect();
    \\  el.removeAttribute('data-seen');
    \\}
    \\globalThis.sheet = new CSSStyleSheet(); sheet.replaceSync('.a { color: red } @media all { .b { top: 0 } .c { left: 0 } }');
    \\globalThis.rules = sheet.cssRules; globalThis.rule = rules[0]; globalThis.group = rules[1]; globalThis.inGroup = group.cssRules[0]; globalThis.ruleStyle = rule.style;
    \\rule.selectorText + rule.selectorText;
    \\// A collection's first read after a change of its document fills it.
    \\globalThis.made = coll.length + tags.length;
    \\// The text an event's or a record's type is given back as is kept the second time it is asked for.
    \\event.type + event.type + record.type + record.type;
    \\'ok'
;

/// One read or call each, and each is one count.
const direct_members = [_][]const u8{
    "if (!signal.aborted) k++;",
    "if (signal.throwIfAborted() === undefined) k++;",
    "if (kids.length === 3) k++;",
    "if (kids.item(0) === span) k++;",
    "if (kids.item(3) === null) k++;",
    "if (list.length === 2) k++;",
    "if (list.item(1) === listed[1]) k++;",
    "if (list.item(2) === null) k++;",
    // An `unsigned long` is modulo 2^32: -1 is an index no list has.
    "if (list.item(-1) === null) k++;",
    // The indexed getter is the same read: V8 asks the list's interceptor.
    "if (kids[0] === span) k++;",
    "if (list[1] === listed[1]) k++;",
    "if (Reflect.get(kids, 0, el) === span) k++;",
    "if (heir[0] === span) k++;",
    // A collection whose tree stands, and an attribute map: the Attr script has.
    "if (coll.length === 2) k++;",
    "if (coll.item(1) === bold) k++;",
    "if (coll.item(2) === null) k++;",
    "if (coll.namedItem('none') === null) k++;",
    "if (coll.namedItem('') === null) k++;",
    "if (coll[1] === bold) k++;",
    "if (tags.length === 1) k++;",
    "if (tags.item(0) === bold) k++;",
    "if (tags[0] === bold) k++;",
    "if (attrs.length === 2) k++;",
    "if (attrs.item(1) === attr) k++;",
    "if (attrs.item(2) === null) k++;",
    "if (attrs[1] === attr) k++;",
    "if (classes.length === 1) k++;",
    "if (classes.contains('x')) k++;",
    "if (classes[0] === 'x') k++;",
    "if (classes.item(9) === null) k++;",
    "if (!classes.contains('y')) k++;",
    "if (!classes.contains('')) k++;",
    "if (event.type === 'hello') k++;",
    "if (event.target === el) k++;",
    "if (event.srcElement === el) k++;",
    "if (event.currentTarget === null) k++;",
    "if (event.eventPhase === 0) k++;",
    "if (!event.cancelBubble) k++;",
    "if (event.bubbles) k++;",
    "if (!event.cancelable) k++;",
    "if (event.returnValue) k++;",
    "if (!event.defaultPrevented) k++;",
    "if (!event.composed) k++;",
    // A Storage is asked for the name of the member first, which it has not.
    "if (store.length === 2) k++;",
    "if (store.getItem('user') === 'ann') k++;",
    "if (store.getItem('none') === null) k++;",
    "if (store.key(0) !== null) k++;",
    "if (store.key(2) === null) k++;",
    // A node the object holds: [SameObject] and cached nowhere (GitHub #785).
    "if (record.target === el) k++;",
    "if (record.type === 'attributes') k++;",
    "if (walker.root === el) k++;",
    "if (walker.currentNode === el) k++;",
    "if (iterator.root === el) k++;",
    "if (iterator.referenceNode === el) k++;",
    "if (iterator.pointerBeforeReferenceNode) k++;",
    // A style sheet's rules, and the objects that are there of them.
    "if (rules.length === 2) k++;",
    "if (rules.item(0) === rule) k++;",
    "if (rules.item(2) === null) k++;",
    "if (rules[1] === group) k++;",
    "if (rule.type === 1) k++;",
    "if (rule.parentRule === null) k++;",
    "if (inGroup.parentRule === group) k++;",
    "if (inGroup.parentStyleSheet === sheet) k++;",
    "if (rule.selectorText === '.a') k++;",
    "if (rule.style === ruleStyle) k++;",
    // [SameObject], kept by a node, an element and an object that is neither.
    "if (el.childNodes === kids) k++;",
    "if (el.classList === classes) k++;",
    "if (controller.signal === signal) k++;",
};

test "each read or call of an object's direct member, and of a kept child, is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (direct_members) |body| {
        const direct = try fixture.answeredAtOnce();
        const entries = try fixture.bindingEntries();
        errdefer std.debug.print("member: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.answeredAtOnce() - direct);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
}

/// A receiver that is not the object's own wrapper or does not implement the
/// interface, an argument with a conversion to run, a list the direct member
/// leaves to the generic one.
const generic_calls = [_][]const u8{
    "try { get(AbortSignal.prototype, 'aborted').call({}); } catch (e) { k++; }",
    "try { get(AbortSignal.prototype, 'aborted').call(controller); } catch (e) { k++; }",
    "try { get(AbortSignal.prototype, 'aborted').call(el); } catch (e) { k++; }",
    "try { get(AbortSignal.prototype, 'aborted').call(new Proxy(signal, {})); } catch (e) { k++; }",
    "try { get(AbortSignal.prototype, 'aborted').call(AbortSignal.prototype); } catch (e) { k++; }",
    "try { get(AbortController.prototype, 'signal').call(signal); } catch (e) { k++; }",
    "try { get(AbortController.prototype, 'signal').call({ 0: 1 }); } catch (e) { k++; }",
    "try { get(Node.prototype, 'childNodes').call(kids); } catch (e) { k++; }",
    "try { get(Element.prototype, 'classList').call(text); } catch (e) { k++; }",
    "try { get(NodeList.prototype, 'length').call(classes); } catch (e) { k++; }",
    "try { get(DOMTokenList.prototype, 'length').call(kids); } catch (e) { k++; }",
    "try { get(Event.prototype, 'type').call(signal); } catch (e) { k++; }",
    "try { get(MutationRecord.prototype, 'target').call(event); } catch (e) { k++; }",
    "try { get(TreeWalker.prototype, 'root').call(iterator); } catch (e) { k++; }",
    "try { get(NodeIterator.prototype, 'root').call(el); } catch (e) { k++; }",
    "try { get(CSSRule.prototype, 'type').call(sheet); } catch (e) { k++; }",
    "try { get(CSSStyleRule.prototype, 'style').call(group); } catch (e) { k++; }",
    "if (rules[2] === undefined) k++;",
    "try { kids.item(); } catch (e) { k++; }",
    "if (kids.item('0') === span) k++;",
    "if (kids.item(4294967296) === span) k++;",
    "if (kids.item({ valueOf() { return 0; } }) === span) k++;",
    "try { classes.contains(); } catch (e) { k++; }",
    "if (!classes.contains(7)) k++;",
    // An index no list has is no property: nothing is answered, and the prototype chain is asked.
    "if (kids[3] === undefined) k++;",
    "if (list[4294967294] === undefined) k++;",
};

test "a call an object's direct member does not know never counts" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (generic_calls) |body| {
        const before = try fixture.counter("direct_member_calls");
        errdefer std.debug.print("call: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(before, try fixture.counter("direct_member_calls"));
    }
}

test "a rule's object and that of its declarations are made for the read that asks for them" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    const read = comptime loopOf("if (rules[i].style.length === 1) k++;");
    for (0..2) |_| {
        try fixture.expectOk("sheet = new CSSStyleSheet(); sheet.replaceSync('.x { top: 0 }'.repeat(100)); rules = sheet.cssRules; rules.length === 100 ? 'ok' : 'rules'");
        const direct = try fixture.answeredAtOnce();
        const wraps = try fixture.counter("plain_object_wraps");
        try fixture.expectOk(read);
        try testing.expect(try fixture.answeredAtOnce() - direct >= 200);
        try testing.expect(try fixture.counter("plain_object_wraps") - wraps >= 200);
    }
}

test "a [SameObject] child is made and tied by the generic getter, once, and is the same object through every collection" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const before = if (counts) try fixture.counter("direct_member_calls") else 0;
    try fixture.expectOk(
        \\globalThis.fresh = new AbortController();
        \\fresh.signal.mark = 'signal';
        \\el.classList.mark = 'classes';
        \\el.childNodes.mark = 'kids';
        \\'ok'
    );
    // The page's script read el.childNodes when it gave every node its wrapper; the other two are first reads.
    if (counts) try testing.expect(try fixture.counter("direct_member_calls") <= before + 1);
    for (0..3) |_| {
        try fixture.collect();
        const direct = if (counts) try fixture.answeredAtOnce() else 0;
        try fixture.expectOk(
            \\fresh.signal.mark === 'signal' && el.classList.mark === 'classes' && el.childNodes.mark === 'kids' ? 'ok' : 'another object';
        );
        if (counts) try testing.expectEqual(direct + 3, try fixture.answeredAtOnce());
    }
}

test "an isolated world's object gives a boolean or a number at once, and its own wrappers never the page's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk("kids.mark = classes.mark = span.mark = listed[0].mark = 'page'; 'ok'");
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_objects__", false);
    try Fixture.expectOkIn(world,
        \\const e = document.getElementById('a');
        \\const bad = [];
        \\for (let i = 0; i < 50; i++) {
        \\  if (e.childNodes.mark !== undefined || e.classList.mark !== undefined) bad.push('a list');
        \\  if (e.childNodes.item(0).mark !== undefined || document.querySelectorAll('p').item(0).mark !== undefined) bad.push('a node of a list');
        \\  if (e.childNodes[0].mark !== undefined || document.querySelectorAll('p')[0].mark !== undefined || e.childNodes[0] !== e.firstChild) bad.push('a node at an index');
        \\  if (e.childNodes !== e.childNodes || e.childNodes.item(0) !== e.firstChild || e.childNodes.length !== 3) bad.push('its own');
        \\  const c = new AbortController();
        \\  if (c.signal !== c.signal || c.signal.aborted) bad.push('a signal');
        \\  const seen = new Event('x');
        \\  e.addEventListener('x', (ev) => { if (ev.target !== e || ev.currentTarget !== e || ev.target.mark !== undefined) bad.push('a target'); }, { once: true });
        \\  e.dispatchEvent(seen);
        \\}
        \\bad.length === 0 ? 'ok' : [...new Set(bad)].join()
    );
    try fixture.expectOk("el.childNodes.mark === 'page' && el.classList === classes && kids.item(0).mark === 'page' ? 'ok' : 'wrong'");
}

test "an event's members are the dispatch's at every step of its path" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\const bad = [];
        \\const host = doc.createElement('div');
        \\el.append(host);
        \\const root = host.attachShadow({ mode: 'open' });
        \\root.innerHTML = '<b><i></i></b>';
        \\const inner = root.firstChild.firstChild;
        \\const seen = [];
        \\const note = (where) => (ev) => seen.push([where, ev.target === inner ? 'inner' : ev.target === host ? 'host' : '?', ev.eventPhase, ev.currentTarget === ev.srcElement].join(' '));
        \\const on = (node, name, options) => node.addEventListener('go', note(name), options);
        \\on(doc, 'doc', true); on(host, 'host'); on(root, 'root', true); on(inner, 'inner'); on(root.firstChild, 'b'); on(el, 'el');
        \\const ev = new Event('go', { bubbles: true, composed: true, cancelable: true });
        \\if (ev.target !== null || ev.currentTarget !== null || ev.eventPhase !== 0 || !ev.composed || !ev.cancelable) bad.push('before');
        \\inner.dispatchEvent(ev);
        \\const want = ['doc host 1 false', 'root inner 1 false', 'inner inner 2 true', 'b inner 3 false', 'host host 2 true', 'el host 3 false'];
        \\if (seen.join() !== want.join()) bad.push(seen.join());
        \\if (ev.target !== host || ev.currentTarget !== null || ev.eventPhase !== 0) bad.push('after');
        \\ev.preventDefault();
        \\if (!ev.defaultPrevented || ev.returnValue) bad.push('canceled');
        \\ev.stopPropagation();
        \\if (!ev.cancelBubble) bad.push('stopped');
        \\ev.initEvent('renamed', false, false);
        \\if (ev.type !== 'renamed' || ev.bubbles || ev.cancelable || ev.defaultPrevented || ev.cancelBubble || ev.target !== null) bad.push('initialized again');
        \\bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
}

test "a list's length and items follow the tree, and a token list's the attribute" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\const bad = [];
        \\const box = doc.createElement('div');
        \\const kids = box.childNodes, classes = box.classList;
        \\const fixed = el.querySelectorAll('span, b');
        \\const check = (when) => {
        \\  let n = 0;
        \\  for (let c = box.firstChild; c !== null; c = c.nextSibling) if (kids[n] !== c || kids.item(n++) !== c) bad.push('item after ' + when);
        \\  if (kids.length !== n || kids.item(n) !== null || kids[n] !== undefined || n in kids || kids !== box.childNodes) bad.push('length after ' + when);
        \\};
        \\check('nothing');
        \\for (let i = 0; i < 20; i++) { box.append(i % 2 ? doc.createTextNode('t') : doc.createElement('i')); if (i % 5 === 0) check('append ' + i); }
        \\box.insertBefore(doc.createElement('u'), box.firstChild); check('insertBefore');
        \\kids.item(7).remove(); check('remove');
        \\box.normalize(); check('normalize');
        \\box.replaceChildren(); check('replaceChildren');
        \\if (classes.length !== 0 || classes.contains('a')) bad.push('no class');
        \\box.className = ' a  b a ';
        \\if (classes.length !== 2 || !classes.contains('a') || !classes.contains('b') || classes.contains('A') || classes.contains('a b')) bad.push('two classes');
        \\classes.remove('a');
        \\if (classes.length !== 1 || classes.contains('a')) bad.push('one class');
        \\box.removeAttribute('class');
        \\if (classes.length !== 0 || classes.contains('b')) bad.push('none');
        \\for (const node of [...fixed]) node.remove();
        \\if (fixed.length !== 2 || fixed.item(0).localName !== 'span' || fixed.item(1).localName !== 'b' || fixed[0] !== fixed.item(0) || fixed[2] !== undefined) bad.push('a static list');
        \\// What stands behind the list answers an index the list has not.
        \\Object.prototype[99] = 'behind';
        \\if (kids[99] !== 'behind' || fixed[99] !== 'behind' || fixed[1].localName !== 'b') bad.push('the prototype chain');
        \\delete Object.prototype[99];
        \\// A live list whose members only a walk knows.
        \\const named = doc.getElementsByName('q');
        \\if (named.length !== 0) bad.push('no name');
        \\box.innerHTML = '<input name=q><input name=q>'; doc.body.append(box);
        \\if (named.length !== 2 || named.item(1) !== box.lastChild || named[1] !== box.lastChild || named[2] !== undefined) bad.push('two names');
        \\// Nodes script never saw: the first read of each makes its wrapper.
        \\box.innerHTML = '<i></i><b></b><u></u>';
        \\const [i, b, u] = [box.childNodes[0], box.childNodes[1], box.childNodes[2]];
        \\if (i.localName + b.localName + u.localName !== 'ibu' || i !== box.firstChild || box.childNodes[1] !== b) bad.push('a first read');
        \\bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
}

test "aborted is the signal's state, for every way a signal is made" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\const bad = [];
        \\const c = new AbortController();
        \\const any = AbortSignal.any([c.signal, new AbortController().signal]);
        \\if (c.signal.aborted || any.aborted) bad.push('before');
        \\let seen;
        \\c.signal.onabort = (ev) => { seen = ev.target === c.signal && ev.target.aborted && any.aborted; };
        \\c.abort();
        \\if (!c.signal.aborted || !any.aborted || !seen) bad.push('after');
        \\if (!AbortSignal.abort().aborted) bad.push('AbortSignal.abort()');
        \\if (AbortSignal.timeout(100000).aborted) bad.push('AbortSignal.timeout()');
        \\bad.length === 0 ? 'ok' : bad.join('; ');
        \\}
    );
}

test "an object of a realm that is gone, and an object whose wrapper a collection took, still answer" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const frame = doc.createElement('iframe');
        \\doc.body.append(frame);
        \\globalThis.goneController = new frame.contentWindow.AbortController();
        \\globalThis.goneSignal = goneController.signal;
        \\globalThis.goneEvent = new frame.contentWindow.Event('x');
        \\globalThis.goneList = frame.contentDocument.body.childNodes;
        \\frame.remove();
        \\'ok'
    );
    for (0..3) |_| {
        try fixture.collect();
        try fixture.expectOk(
            \\{
            \\const bad = [];
            \\if (goneController.signal !== goneSignal || goneSignal.aborted) bad.push('the gone signal');
            \\if (goneEvent.type !== 'x' || goneEvent.target !== null) bad.push('the gone event');
            \\if (goneList.length !== 0 || goneList.item(0) !== null) bad.push('the gone list');
            \\// Only the element holds its lists' objects from here: script keeps none of them.
            \\if (el.childNodes.length !== el.childNodes.length || el.childNodes.item(0) !== el.firstChild || el.childNodes[2] !== el.lastChild || !el.classList.contains('x')) bad.push('a list nothing keeps');
            \\bad.length === 0 ? 'ok' : bad.join('; ');
            \\}
        );
    }
}

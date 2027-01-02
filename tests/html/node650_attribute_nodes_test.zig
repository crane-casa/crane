//! An attribute node that a page makes itself: `document.createAttribute(name)`, `document.createAttributeNS(space, name)`
//! (GitHub #1061; DOM 4.5, 4.9.2).
//!
//! The page's own elements, texts, comments and fragments are made and dropped in as many instructions as in the browsers, and an
//! attribute took five times as many: the general way of the bindings, copies of its name, a state of its own beside its node, and the
//! whole destruction chain at its end.
//!
//! What this file pins:
//! - it engages: a valid name in lowercase is answered at once, on a page of HTML and in a document of XML, and so is one in a namespace;
//! - its name is looked for once, however many a page makes of it, and it is never another's; its value is written at once until it is an
//!   element's;
//! - it asks the heap for nothing once others have ended, and it ends the plain way, with its name and its value;
//! - it is what DOM says it is: its name for each kind of name, its errors, its value, its element, before it is an element's, while it is
//!   and after, whoever writes the value; a copy, an import; an attribute that a page keeps is not another's by then;
//! - its Browser counts no name and no value of one that is gone, and one that stands when the Browser ends leaks nothing.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const bind621_page = @import("bind621_page.zig");
const helpers = @import("refcount_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");
const give_up = @import("give_up");

const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Of a hundred: something may be owed at one call's return, which the generic callback pays.
const nearly_all = 95;

const xlink = "'http://www.w3.org/1999/xlink'";

const answered_at_once = [_][]const u8{
    "document.createAttribute('x').name === 'x'",
    "document.createAttribute('data-id').localName === 'data-id'",
    "document.createAttribute('a:b').prefix === null",
    "document.createAttribute('data-' + i).name === 'data-' + i",
    "xml.createAttribute('x').ownerDocument === xml",
    "xml.createAttribute('data-id').value === ''",
    "document.createAttributeNS(null, 'x').name === 'x'",
    "document.createAttributeNS('', 'x').namespaceURI === null",
    "document.createAttributeNS(undefined, 'viewBox').localName === 'viewBox'",
    "document.createAttributeNS(" ++ xlink ++ ", 'xlink:href').localName === 'href'",
    "document.createAttributeNS(" ++ xlink ++ ", 'href').prefix === null",
    "xml.createAttributeNS('http://www.w3.org/XML/1998/namespace', 'xml:lang').prefix === 'xml'",
};

test "node650: an attribute that a page makes is answered at once" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.xml = new DOMParser().parseFromString('<a/>', 'text/xml'); document.createAttribute('first'); xml.createAttribute('first'); 'ok'");
    var wrong: usize = 0;
    inline for (answered_at_once) |body| {
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf("if (" ++ body ++ ") k++;"));
        const entered = try fixture.bindingEntries() - entries;
        if (entered > 100 - nearly_all) {
            std.debug.print("{s}: {d} of 100 took the generic way\n", .{ body, entered });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

const generic_calls = [_][]const u8{
    // An upper case letter is lowercased on a page of HTML, and only there.
    "if (document.createAttribute('viewBox').name === 'viewbox') k++;",
    "if (document.createAttribute(5).name === '5') k++;",
    "if (document.createAttribute(null).name === 'null') k++;",
    "if (document.createAttribute({ toString: () => 'x' }).name === 'x') k++;",
    "try { document.createAttribute(''); } catch (e) { if (e.name === 'InvalidCharacterError' && e instanceof DOMException) k++; }",
    "try { document.createAttribute('a b'); } catch (e) { if (e.name === 'InvalidCharacterError') k++; }",
    "try { document.createAttribute(); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { document.createAttribute(Symbol()); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { document.createAttributeNS(null, 'a:b'); } catch (e) { if (e.name === 'NamespaceError') k++; }",
    "if (document.createAttributeNS('urn:its-own', 'a:b').prefix === 'a') k++;",
};

test "node650: an attribute whose name asks for more is the generic callback's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (generic_calls) |body| {
        const before = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        const entries = try fixture.bindingEntries() - before;
        errdefer std.debug.print("{s}: {d} binding entries\n", .{ body, entries });
        if (counts) try testing.expect(entries >= 100);
    }
}

/// How many names of attributes the page's Browser has looked for by their characters.
fn namesAsked(fixture: *Fixture) !u64 {
    const scope = (try fixture.realm()).browserScope() orelse return error.NoBrowserScope;
    return (dom.attribute_names.tableOf(scope) orelse return error.NoNames).asked;
}

const again_and_again = [_][]const u8{
    "document.createAttribute('x').name === 'x'",
    "document.createAttribute('data-id').name === 'data-id'",
    "document.createAttribute('a:b').prefix === null",
    "(i % 2 ? xml : document).createAttribute('aria-its-own').name === 'aria-its-own'",
    "document.createAttributeNS(null, 'viewBox').name === 'viewBox'",
    "document.createAttributeNS(" ++ xlink ++ ", 'xlink:href').localName === 'href'",
    "document.createAttributeNS(" ++ xlink ++ ", 'data:id').prefix === 'data'",
};

test "node650: the name that a page makes attributes of again and again is looked for once" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.xml = new DOMParser().parseFromString('<a/>', 'text/xml'); document.createAttribute('data-first'); 'ok'");
    var wrong: usize = 0;
    inline for (again_and_again) |body| {
        const before = try namesAsked(&fixture);
        try fixture.expectOk(comptime loopOf("if (" ++ body ++ ") k++;"));
        const asked = try namesAsked(&fixture) - before;
        if (asked > 100 - nearly_all) {
            std.debug.print("{s}: {d} of 100 looked for the name\n", .{ body, asked });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "node650: one text names an attribute of its own in each namespace, and never what another name was" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.same = (a, b, what) => { if (a !== b) throw new Error(`${what}: ${a} is not ${b}`); };
        \\globalThis.names = ['data-a', 'data-b', 'data-c', 'data-d', 'data-e', 'data-f', 'data-g', 'data-h', 'data-i', 'data-j', 'data-k', 'x-l'];
        \\(() => {
        \\  const X = 'http://www.w3.org/1999/xlink', M = 'http://www.w3.org/1998/Math/MathML';
        \\  const said = (a) => [a.namespaceURI, a.prefix, a.localName, a.name].join();
        \\  const refused = (make) => { try { return said(make()); } catch (e) { return e.name; } };
        \\  for (let round = 0; round < 20; round++) {
        \\    same(said(document.createAttribute('a:b')), ',,a:b,a:b', 'a colon in a local name');
        \\    same(refused(() => document.createAttributeNS(null, 'a:b')), 'NamespaceError', 'a prefix in no namespace');
        \\    same(said(document.createAttributeNS(X, 'a:b')), X + ',a,b,a:b', 'a prefix');
        \\    same(said(document.createAttributeNS(M, 'a:b')), M + ',a,b,a:b', 'a prefix in another namespace');
        \\    same(said(document.createAttribute('href')), ',,href,href', 'a known name');
        \\    same(said(document.createAttributeNS(X, 'href')), X + ',,href,href', 'a known name in a namespace');
        \\    same(said(document.createAttributeNS(null, 'href')), ',,href,href', 'and in none');
        \\    same(said(document.createAttributeNS('urn:its-own', 'href')), 'urn:its-own,,href,href', 'and in one of the page\'s own');
        \\  }
        \\})(); 'ok'
    );
    // Names come and go, more than the Browser keeps of those that nothing names: the number that one had is another's then.
    for (0..12) |round| {
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 60; i++) {{ const name = names[(i * 5 + {d}) % (i % 2 ? 12 : 5)]; same(document.createAttribute(name).name, name, 'a name'); }} 'ok'", .{round});
        defer testing.allocator.free(source);
        try fixture.expectOk(source);
        try fixture.collect();
        try loop_settle.settle(fixture.browser);
    }
}

test "node650: the value of an attribute that is no element's is written at once" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.own = document.createAttribute('title'); own.value = 'first'; 'ok'");
    var wrong: usize = 0;
    inline for (.{ "own.value = 'x'; if (own.value === 'x') k++;", "own.value = ''; if (own.value === '') k++;", "own.value = 'value ' + i; if (own.value === 'value ' + i) k++;", "if (Object.assign(document.createAttribute('lang'), { value: 'en' }).value === 'en') k++;" }) |body| {
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        const entered = try fixture.bindingEntries() - entries;
        if (entered > 100 - nearly_all) {
            std.debug.print("{s}: {d} of 100 took the generic way\n", .{ body, entered });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
    // An element's goes to the element, and who asked is told.
    try fixture.expectOk(
        \\(() => {
        \\  const e = document.createElement('p'), told = []; customElements.define('n-told', class extends HTMLElement { static observedAttributes = ['title']; attributeChangedCallback(...all) { told.push(all.slice(0, 3).join()); } });
        \\  const mine = document.createElement('n-told'), observer = new MutationObserver(() => {}); observer.observe(e, { attributes: true, attributeOldValue: true });
        \\  own.value = 'before'; e.setAttributeNode(own); own.value = 'its';
        \\  const theirs = document.createAttribute('title'); theirs.value = 'one'; mine.setAttributeNode(theirs); theirs.value = 'two'; mine.removeAttributeNode(theirs); theirs.value = 'three';
        \\  const said = [e.title, own.value, observer.takeRecords().map((r) => r.oldValue).join(), told.join(';'), theirs.value, mine.hasAttribute('title')].join('|');
        \\  return said === 'its|its|,before|title,,one;title,one,two;title,two,|three|false' ? 'ok' : said;
        \\})()
    );
}

fn storageIsUsedAgain() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const slab = &page.browser.scope.slab;
    // With the collections that V8 thinks of itself, by garbage of the engine's own behind the nodes: what is dead then is storage for the next ones, but the newest.
    const count = 15_000;
    const garbage = "for (let i = 0; i < 2200; i++) globalThis.last = new Array(1000).fill(i);";
    for ([_][]const u8{ "document.createAttribute('x')", "document.createAttribute('data-' + i % 100)", "Object.assign(document.createAttribute('title'), { value: 'number ' + i })", "document.createAttributeNS('http://www.w3.org/1999/xlink', 'xlink:href')" }) |make| {
        errdefer std.debug.print("of {s}\n", .{make});
        const source = try std.fmt.allocPrint(testing.allocator, "(function () {{ for (let i = 0; i < {d}; i++) {{ {s}; }} }})(); {s}", .{ count, make, garbage });
        defer testing.allocator.free(source);
        // The first round makes what the count begins with.
        try page.run(source);
        const before = slab.stats().total_allocated;
        try page.run(source);
        const asked = slab.stats().total_allocated - before;
        errdefer std.debug.print("the heap was asked {d} times for {d}\n", .{ asked, count });
        try testing.expect(asked <= count * 3 / 10);
        try page.run("TestUtils.gc();");
        while (!page.browser.agent_host.deferred_teardown.isEmpty()) _ = try page.browser.runEventLoopBlocking(20);
    }
}

test "node650: an attribute that a page makes is written where one that it dropped was" {
    try helpers.onFreshThread(storageIsUsedAgain);
}

fn endsPlainly() !void {
    const page = try helpers.Page.open();
    defer page.close();
    for ([_]struct { make: []const u8, plain: bool = true }{
        .{ .make = "document.createAttribute('x')" },
        .{ .make = "document.createAttribute('data-of-its-own')" },
        .{ .make = "document.createAttributeNS('http://www.w3.org/1999/xlink', 'xlink:href')" },
        .{ .make = "Object.assign(document.createAttribute('title'), { value: 'a value of its own' })" },
        // One that was an element's, and is none's any more.
        .{ .make = "(() => { const e = document.createElement('p'), a = document.createAttribute('title'); e.setAttributeNode(a); a.value = 'x'; return e.removeAttributeNode(a); })()" },
        .{ .make = "(() => { const e = document.createElement('p'), a = document.createAttribute('title'); (globalThis.elements ??= []).push(e); e.setAttributeNode(a); return a; })()", .plain = false },
    }) |made| {
        errdefer std.debug.print("{s}\n", .{made.make});
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.node = {s};", .{made.make});
        defer testing.allocator.free(source);
        try page.run(source);
        const node = try page.node("node");
        if (!made.plain) {
            // Its element keeps its wrapper, and names it in its rare data.
            try testing.expect(dom.plain_teardown.refusedBy(node).contains(.object));
            continue;
        }
        // Counted, so that it outlives its wrapper.
        dom.refcount.holderRef(node);
        try page.run("globalThis.node = null;");
        const deadline = give_up.Deadline.default();
        while (!node.wrapper.isEmpty()) {
            try page.collect();
            if (deadline.expired()) return error.TestConditionNeverCame;
        }
        // Nothing else of it is anywhere but in its State and in its Browser's tables.
        var words = dom.plain_teardown.refusedBy(node);
        words.remove(.counts);
        errdefer std.debug.print("refused by {any}\n", .{words});
        try testing.expectEqual(dom.plain_teardown.Words.empty, words);
        dom.refcount.holderDeref(node);
        try page.collect();
    }
}

test "node650: an attribute that is no element's ends the plain way, with its name and its value" {
    try helpers.onFreshThread(endsPlainly);
}

fn whatItIs() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.is = (what, got, want) => { if (!Object.is(got, want)) throw new Error(`${what}: ${String(got)} for ${String(want)}`); };
        \\globalThis.fails = (what, name, f) => { let got = 'nothing'; try { f(); } catch (e) { got = e.name; } is(what, got, name); };
        \\globalThis.xml = new DOMParser().parseFromString('<a/>', 'text/xml'); globalThis.el = document.createElement('div');
    );
    // Its names, in documents of both kinds. Three rounds: the first is the generic callback's, the next are made as it was.
    for (0..3) |_| try page.run(
        \\(function () {
        \\  const lower = (s) => s.replace(/[A-Z]/g, (c) => c.toLowerCase());
        \\  for (const [of, doc] of [['a page', document], ['XML', xml]]) {
        \\    for (const name of ['x', 'title', 'TITLE', 'viewBox', 'data-Id', 'a:b', ':', '1', '"', "'", '<', '\u00c9', '\u65e5\u672c', '\u{1F600}', 'x'.repeat(40), 'X'.repeat(200), undefined, null, 5, true, { toString: () => 'Y' }]) {
        \\      const attr = doc.createAttribute(name), want = doc === document ? lower(String(name)) : String(name), what = `${String(name)} in ${of}`;
        \\      is(what + ': name', attr.name, want); is(what + ': localName', attr.localName, want); is(what + ': nodeName', attr.nodeName, want);
        \\      is(what + ': namespaceURI', attr.namespaceURI, null); is(what + ': prefix', attr.prefix, null); is(what + ': value', attr.value, ''); is(what + ': nodeValue', attr.nodeValue, ''); is(what + ': textContent', attr.textContent, '');
        \\      is(what + ': ownerDocument', attr.ownerDocument, doc); is(what + ': ownerElement', attr.ownerElement, null); is(what + ': specified', attr.specified, true); is(what + ': nodeType', attr.nodeType, 2);
        \\      is(what + ': parentNode', attr.parentNode, null); is(what + ': firstChild', attr.firstChild, null); is(what + ': childNodes', attr.childNodes.length, 0); is(what + ': isConnected', attr.isConnected, false); is(what + ': getRootNode', attr.getRootNode(), attr); is(what + ': baseURI', attr.baseURI, doc.baseURI);
        \\      is(what + ': its kind', Object.getPrototypeOf(attr), Attr.prototype);
        \\    }
        \\    for (const name of ['', ' ', 'a b', 'a\tb', 'a\nb', 'a\fb', 'a\rb', 'a/b', 'a>b', 'a=b', '=', '\0', 'a\0']) fails(JSON.stringify(name) + ' in ' + of, 'InvalidCharacterError', () => doc.createAttribute(name));
        \\  }
        \\  // A namespace and a qualified name: [namespace, qualified name, prefix, local name], or the error.
        \\  const XLINK = 'http://www.w3.org/1999/xlink', XML = 'http://www.w3.org/XML/1998/namespace', XMLNS = 'http://www.w3.org/2000/xmlns/';
        \\  for (const [space, name, prefix, local] of [
        \\    [null, 'x', null, 'x'], [undefined, 'x', null, 'x'], ['', 'x', null, 'x'], [null, 'viewBox', null, 'viewBox'], [null, 'X', null, 'X'], [XLINK, 'xlink:href', 'xlink', 'href'], [XLINK, 'href', null, 'href'], [XLINK, 'a:href', 'a', 'href'], [XLINK, 'xlink:mine', 'xlink', 'mine'],
        \\    [XML, 'xml:lang', 'xml', 'lang'], [XML, 'lang', null, 'lang'], [XMLNS, 'xmlns', null, 'xmlns'], [XMLNS, 'xmlns:a', 'xmlns', 'a'], ['urn:a', 'a:b', 'a', 'b'], ['urn:a', 'b', null, 'b'], ['x'.repeat(300), 'a:b', 'a', 'b'], ['urn:a', '\u65e5:\u672c', '\u65e5', '\u672c'],
        \\  ]) {
        \\    const attr = document.createAttributeNS(space, name), what = `${space} ${name}`;
        \\    is(what + ': namespaceURI', attr.namespaceURI, space ? space : null); is(what + ': prefix', attr.prefix, prefix); is(what + ': localName', attr.localName, local); is(what + ': name', attr.name, name); is(what + ': nodeName', attr.nodeName, name); is(what + ': value', attr.value, '');
        \\  }
        \\  for (const [space, name, error] of [[null, 'a:b', 'NamespaceError'], ['', 'a:b', 'NamespaceError'], [XLINK, 'xml:a', 'NamespaceError'], [XLINK, 'xmlns', 'NamespaceError'], [XLINK, 'xmlns:a', 'NamespaceError'], [XMLNS, 'a', 'NamespaceError'], [XMLNS, 'a:b', 'NamespaceError'], [null, 'xmlns', 'NamespaceError'],
        \\    [null, '', 'InvalidCharacterError'], [XLINK, '', 'InvalidCharacterError'], [XLINK, 'a b', 'InvalidCharacterError'], [XLINK, ':a', 'InvalidCharacterError'], [XLINK, 'a:', 'InvalidCharacterError'], [null, 'a=b', 'InvalidCharacterError']]) fails(`${space} ${name}`, error, () => document.createAttributeNS(space, name));
        \\  // A name that goes wrong is read after its document is asked for, and no other's.
        \\  for (const wrong of [{}, el, null, undefined]) fails('called on ' + wrong, 'TypeError', () => Document.prototype.createAttribute.call(wrong, 'x'));
        \\})();
    );
    // Its value and its element.
    for (0..3) |_| try page.run(
        \\(function () {
        \\  for (const [what, make] of [['of no namespace', () => document.createAttribute('data-a')], ['of a known name', () => document.createAttribute('title')], ['of XLink', () => document.createAttributeNS('http://www.w3.org/1999/xlink', 'xlink:href')], ['of its own', () => document.createAttributeNS('urn:a', 'p:b')]]) {
        \\    const attr = make(), other = make(), first = document.createElement('p'), second = document.createElement('p');
        \\    is(what + ': another', attr !== other && attr.isEqualNode(other), true);
        \\    for (const [write, want] of [['v', 'v'], ['v', 'v'], ['', ''], [null, 'null'], [5, '5'], ['long '.repeat(200), 'long '.repeat(200)], ['\u00e9', '\u00e9']]) { attr.value = write; is(what + ': a value', attr.value, want); is(what + ': the other one', other.value, ''); }
        \\    attr.nodeValue = 'n'; is(what + ': nodeValue', attr.value, 'n'); attr.textContent = 't'; is(what + ': textContent', attr.value, 't'); is(what + ': differs', attr.isEqualNode(other), false);
        \\    // An element takes it, value and all.
        \\    is(what + ': nothing was there', first.setAttributeNode(attr), null); is(what + ': its element', attr.ownerElement, first); is(what + ': the value there', first.getAttributeNS(attr.namespaceURI, attr.localName), 't'); is(what + ': the node there', first.getAttributeNodeNS(attr.namespaceURI, attr.localName), attr); is(what + ': in the list', first.attributes[0], attr);
        \\    is(what + ': again', first.setAttributeNode(attr), attr); fails(what + ': in use', 'InUseAttributeError', () => second.setAttributeNode(attr));
        \\    // One value, whoever writes it.
        \\    first.setAttributeNS(attr.namespaceURI, attr.name, 'by the element'); is(what + ': the element wrote', attr.value, 'by the element'); attr.value = 'by the node'; is(what + ': the node wrote', first.getAttribute(attr.name), 'by the node');
        \\    // Another in its place; what it was is what it had.
        \\    other.value = 'o'; is(what + ': the one before', first.setAttributeNode(other), attr); is(what + ': no element', attr.ownerElement, null); is(what + ': keeps its value', attr.value, 'by the node'); is(what + ': the new value', first.getAttribute(attr.name), 'o');
        \\    is(what + ': another element', second.setAttributeNode(attr), null); is(what + ': its value goes along', second.getAttribute(attr.name), 'by the node');
        \\    second.removeAttributeNS(attr.namespaceURI, attr.localName); is(what + ': removed', attr.ownerElement, null); is(what + ': still has it', attr.value, 'by the node'); attr.value = 'later'; is(what + ': its own again', attr.value, 'later'); is(what + ': the element has none', second.hasAttributes(), false);
        \\    is(what + ': removed as a node', first.removeAttributeNode(other), other); is(what + ': with its value', other.value, 'o');
        \\    // Copies.
        \\    const copy = attr.cloneNode(true), there = xml.importNode(attr, false); is(what + ': a copy', copy !== attr && copy.isEqualNode(attr) && copy.ownerElement === null, true); is(what + ': its name', copy.name, attr.name); is(what + ': the copy\'s document', copy.ownerDocument, document);
        \\    is(what + ': imported', there.ownerDocument, xml); is(what + ': equal', there.isEqualNode(attr), true); is(what + ': adopted', xml.adoptNode(attr), attr); is(what + ': its new document', attr.ownerDocument, xml); is(what + ': its value', attr.value, 'later');
        \\  }
        \\})();
    );
}

test "node650: an attribute that a page makes is what DOM says it is, before it is an element's, while it is and after" {
    try helpers.onFreshThread(whatItIs);
}

fn keptOnesStay() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const scope = page.browser.scope;
    try page.run(
        \\globalThis.kept = [];
        \\globalThis.make = (round) => { for (let i = 0; i < 600; i++) {
        \\  const attr = i % 3 ? document.createAttribute('data-' + round + '-' + i) : document.createAttributeNS('urn:' + (i % 7), 'p:n' + i); attr.value = 'v' + round + '-' + i; attr.mine = i;
        \\  if (i % 5 === 0) { const e = document.createElement('p'); e.setAttributeNode(attr); if (i % 2) e.setAttributeNode(document.createAttribute(attr.name)); }
        \\  if (i % 40 === 0) kept.push([attr, attr.name, attr.value, i]);
        \\} };
        \\globalThis.check = () => { for (const [attr, name, value, i] of kept) if (attr.name !== name || attr.value !== value || attr.mine !== i) throw new Error(`${name}=${value} is ${attr.name}=${attr.value} now`); };
    );
    for (0..6) |round| {
        const source = try std.fmt.allocPrint(testing.allocator, "make({d}); check();", .{round});
        defer testing.allocator.free(source);
        try page.run(source);
        try page.run("TestUtils.gc(); check();");
        try loop_settle.settle(page.browser);
    }
    // The names and the values of those that are gone are nobody's.
    const names = dom.attribute_names.tableOf(scope) orelse return error.NoNames;
    const values = dom.attribute_values.tableOf(scope) orelse return error.NoValues;
    try page.run("kept.length = 0; TestUtils.gc();");
    try loop_settle.settle(page.browser);
    try page.run("TestUtils.gc();");
    try loop_settle.settle(page.browser);
    errdefer std.debug.print("{d} names and {d} values are counted\n", .{ names.count(), values.liveCount() });
    try testing.expect(names.count() < 40);
    try testing.expect(values.liveCount() < 60);
    // Some stand when the Browser ends: an element's, one with a value, one that nobody but a table holds.
    try page.run("make(9); globalThis.last = [document.createAttribute('last'), Object.assign(document.createAttribute('data-last'), { value: 'x'.repeat(5000) })];");
}

test "node650: an attribute that a page keeps stays what it is, and nothing is left of the others" {
    try helpers.onFreshThread(keptOnesStay);
}

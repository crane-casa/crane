//! `document.createElement(name)` for a name HTML defines, in an HTML document, with no options, is answered from the
//! call's own words, and the element is made as the document's last one of the name was (GitHub #650; engines/v8
//! direct_members.zig `tryAnswerMade`, dom.prepared_elements).
//!
//! It is the commonest thing a page's script asks of the DOM, and cost 9,855 instructions with the element's death in it
//! where Chrome's costs 1,485.
//!
//! What this file pins:
//! - it engages: from the second element of a name on, for every name whose elements are their State alone, one count of
//!   the adapter's `direct_member_calls` a call and no binding entry; from the top level and from a hot function with
//!   captured locals, whose calls the optimizing compiler makes in place;
//! - it does not engage where anything more is asked, and the generic callback answers there;
//! - the element is the one "create an element" makes, for every name, in every kind of document, in its document's realm;
//! - it is a whole element, whatever is done to it next;
//! - nothing of a document it changed since is remembered wrongly: its custom element registry;
//! - what the receiver, the context and the name of a call come to is asked once for as many calls as say the same, and
//!   again after anything that may change it: a collection, another document, another realm, a realm's end;
//! - a call at whose return the agent owes something is one of them, and pays it.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const core = @import("html_core");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const names = core.tag_name_intern.html_tag_names;

/// Names whose elements are their State alone, two that no table has and nobody defined among them (GitHub #1104), and names whose elements
/// are more from the start: an arena, a load's state. A name that a table has and that is no element of HTML's is made by its steps.
/// (tests/html/node650_prepared_elements_test.zig says of every name which it is.)
const plain_names = [_][]const u8{ "div", "span", "p", "a", "b", "i", "em", "strong", "ul", "ol", "li", "h1", "section", "article", "header", "label", "code", "br", "table", "tbody", "tr", "td", "button", "select", "input", "textarea", "form", "img", "template", "canvas", "option", "style", "details", "script", "link", "slot", "foo", "x-foo" };
const other_names = [_][]const u8{ "iframe", "video", "title", "blink", "svg" };

const Calls = struct {
    direct: i64,
    entries: u64,

    fn read(fixture: *Fixture) !Calls {
        return .{ .direct = try fixture.counter("direct_member_calls"), .entries = try fixture.bindingEntries() };
    }

    fn since(self: Calls, before: Calls) Calls {
        return .{ .direct = self.direct - before.direct, .entries = self.entries - before.entries };
    }
};

/// Of a hundred calls: a collection or the report of the DOM's bytes may be owed at one, which the generic callback pays.
const nearly_all = 95;

fn hundredOf(fixture: *Fixture, comptime name: []const u8) !Calls {
    try fixture.expectOk("doc.createElement('" ++ name ++ "'); 'ok'");
    const before = try Calls.read(fixture);
    try fixture.expectOk(comptime loopOf("if (doc.createElement('" ++ name ++ "')) k++;"));
    return (try Calls.read(fixture)).since(before);
}

test "from its second time on, a name whose elements are their State alone is made with no binding entry" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (plain_names) |name| {
        const made = try hundredOf(&fixture, name);
        errdefer std.debug.print("{s}: {d} direct, {d} binding entries\n", .{ name, made.direct, made.entries });
        try testing.expect(made.direct >= nearly_all);
        try testing.expectEqual(@as(u64, @intCast(100 - made.direct)), made.entries);
    }
    inline for (other_names) |name| {
        const made = try hundredOf(&fixture, name);
        errdefer std.debug.print("{s}: {d} direct, {d} binding entries\n", .{ name, made.direct, made.entries });
        try testing.expectEqual(@as(i64, 0), made.direct);
        try testing.expectEqual(@as(u64, 100), made.entries);
    }
}

test "a hot function with captured locals makes them so too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.component = ((doc) => {
        \\  let made = 0;
        \\  const element = (name) => { made++; return doc.createElement(name); };
        \\  return { row: () => [element('tr'), element('td'), element('td')], count: () => made };
        \\})(document);
        \\for (let i = 0; i < 20000; i++) component.row();
        \\component.count() === 60000 ? 'ok' : 'made ' + component.count()
    );
    const before = try Calls.read(&fixture);
    try fixture.expectOk("for (let i = 0; i < 100; i++) component.row(); 'ok'");
    const made = (try Calls.read(&fixture)).since(before);
    try testing.expect(made.direct >= 3 * nearly_all);
}

/// Two more realms and two more kinds of document.
const setup =
    \\globalThis.xml = new DOMParser().parseFromString('<r/>', 'application/xml');
    \\globalThis.xhtml = document.implementation.createDocument('http://www.w3.org/1999/xhtml', 'html');
    \\globalThis.parsed = new DOMParser().parseFromString('<p>x', 'text/html');
    \\globalThis.frame = document.body.appendChild(document.createElement('iframe'));
    \\globalThis.other = frame.contentDocument;
    \\globalThis.create = Document.prototype.createElement;
    \\globalThis.kind = (e) => Object.prototype.toString.call(e).slice(8, -1);
    \\globalThis.otherCreate = frame.contentWindow.Document.prototype.createElement;
    \\for (const d of [document, xml, xhtml, parsed, other]) { d.createElement('div'); d.createElement('div'); }
    \\'ok'
;

/// Calls that ask for more than a name HTML defines in the function's own document, or for none. Each element is known by
/// its class string: `nodeName` is answered directly, and would be counted.
const generic_calls = [_][]const u8{
    // A name to lowercase, one that is no element of HTML's.
    "if (kind(doc.createElement('DIV')) === 'HTMLDivElement') k++;",
    "if (kind(doc.createElement('blink')) === 'HTMLUnknownElement') k++;",
    "if (kind(doc.createElement('svg')) === 'HTMLUnknownElement') k++;",
    "if (kind(doc.createElement('No-Such')) === 'HTMLElement') k++;",
    // An argument to convert, and options, whatever they are.
    "if (kind(doc.createElement({ toString() { return 'div'; } })) === 'HTMLDivElement') k++;",
    "if (kind(doc.createElement(null)) === 'HTMLUnknownElement') k++;",
    "if (kind(doc.createElement('div', undefined)) === 'HTMLDivElement') k++;",
    "if (kind(doc.createElement('div', {})) === 'HTMLDivElement') k++;",
    "if (kind(doc.createElement('div', 'x')) === 'HTMLDivElement') k++;",
    // A document that is not HTML.
    "if (kind(xml.createElement('div')) === 'Element') k++;",
    "if (kind(xhtml.createElement('div')) === 'HTMLDivElement') k++;",
    // A document of another realm than the function's.
    "if (kind(create.call(other, 'div')) === 'HTMLDivElement') k++;",
    "if (kind(otherCreate.call(doc, 'div')) === 'HTMLDivElement') k++;",
    // What throws. (An exception's `name` is read by a direct member.)
    "try { doc.createElement(); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { doc.createElement(Symbol()); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { doc.createElement(''); } catch (e) { if (e instanceof DOMException) k++; }",
    "try { doc.createElement('a b'); } catch (e) { if (e instanceof DOMException) k++; }",
    "try { create.call(el, 'div'); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { create.call({}, 'div'); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { create.call(new Proxy(doc, {}), 'div'); } catch (e) { if (e instanceof TypeError) k++; }",
};

test "a call that asks for anything more is the generic callback's" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    inline for (generic_calls) |body| {
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(body));
        testing.expectEqual(before, try fixture.counter("direct_member_calls")) catch |err| {
            std.debug.print("call: {s}\n", .{body});
            return err;
        };
    }
}

test "a document a parser made and a frame's own make theirs directly, each in its own realm" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    if (counts) {
        inline for (.{ "if (parsed.createElement('div')) k++;", "if (other.createElement('div')) k++;", "if (otherCreate.call(other, 'div')) k++;" }) |body| {
            const before = try Calls.read(&fixture);
            try fixture.expectOk(comptime loopOf(body));
            const made = (try Calls.read(&fixture)).since(before);
            errdefer std.debug.print("call: {s}: {d} direct\n", .{ body, made.direct });
            try testing.expect(made.direct >= nearly_all);
        }
    }
    try fixture.expectOk(
        \\const bad = [];
        \\const W = frame.contentWindow;
        \\const realm = (what, made, want, owner) => {
        \\  if (!(made instanceof want.HTMLDivElement)) bad.push(what + ': another realm');
        \\  if (Object.getPrototypeOf(made) !== want.HTMLDivElement.prototype) bad.push(what + ': another prototype');
        \\  if (made.ownerDocument !== owner) bad.push(what + ': another document');
        \\};
        \\realm('own', doc.createElement('div'), window, doc);
        \\realm('parsed', parsed.createElement('div'), window, parsed);
        \\realm('frame', other.createElement('div'), W, other);
        \\realm('this function, frame document', create.call(other, 'div'), W, other);
        \\realm('frame function, this document', otherCreate.call(doc, 'div'), window, doc);
        \\bad.length === 0 ? 'ok' : bad.join('; ')
    );
}

test "the element is the one create an element makes, for every name and in every kind of document" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    // The oracle is the same call with options, which the generic callback answers from its first step.
    try fixture.expectOk("globalThis.names = " ++ comptime namesAsScript() ++ "; 'ok'");
    try fixture.expectOk(
        \\const bad = [];
        \\const facts = {
        \\  prototype: (e) => Object.getPrototypeOf(e), constructor: (e) => e.constructor, tag: Object.prototype.toString,
        \\  nodeType: (e) => e.nodeType, nodeName: (e) => e.nodeName, tagName: (e) => e.tagName, localName: (e) => e.localName,
        \\  namespaceURI: (e) => e.namespaceURI, prefix: (e) => e.prefix, ownerDocument: (e) => e.ownerDocument, baseURI: (e) => e.baseURI,
        \\  isConnected: (e) => e.isConnected, parentNode: (e) => e.parentNode, previousSibling: (e) => e.previousSibling, nextSibling: (e) => e.nextSibling,
        \\  root: (e) => e.getRootNode() === e, children: (e) => e.childNodes.length, first: (e) => e.firstChild,
        \\  attributes: (e) => e.attributes.length, names: (e) => e.getAttributeNames().length, id: (e) => e.id, className: (e) => e.className,
        \\  html: (e) => e.outerHTML, text: (e) => e.textContent, shadowRoot: (e) => e.shadowRoot, registry: (e) => e.customElementRegistry,
        \\  defined: (e) => e.matches(':defined'), matches: (e) => e.matches(e.localName), own: (e) => Reflect.ownKeys(e).length, extensible: Object.isExtensible,
        \\  title: (e) => e.title, hidden: (e) => e.hidden, style: (e) => e.style.cssText, data: (e) => Object.keys(e.dataset).length, slot: (e) => e.assignedSlot,
        \\};
        \\for (const d of [doc, parsed, other]) for (const name of names) {
        \\  const first = d.createElement(name), want = d.createElement(name, {}), got = d.createElement(name);
        \\  if (got === first) bad.push(name + ' is the same object');
        \\  for (const [what, read] of Object.entries(facts)) {
        \\    const a = what === 'tag' ? read.call(got) : read(got), b = what === 'tag' ? read.call(want) : read(want);
        \\    if (!Object.is(a, b)) bad.push(name + ' ' + what + ': ' + String(a) + ' for ' + String(b));
        \\  }
        \\  if (!got.isEqualNode(want) || !want.isEqualNode(got)) bad.push(name + ' is not equal');
        \\}
        \\bad.length === 0 ? 'ok' : bad.slice(0, 12).join('; ')
    );
}

fn namesAsScript() []const u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        var out: []const u8 = "[";
        for (names) |name| out = out ++ "'" ++ name ++ "',";
        return out ++ "]";
    }
}

test "it is a whole element, whatever is done to it next" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(
        \\const bad = [];
        \\const same = (what, got, want) => { if (!Object.is(got, want)) bad.push(what + ': ' + String(got) + ' for ' + String(want)); };
        \\const make = () => doc.createElement('div');
        \\for (let i = 0; i < 3; i++) {
        \\  const e = make(), f = make();
        \\  e.setAttribute('id', 'made' + i); e.className = 'a b'; e.dataset.x = '1'; e.style.color = 'red';
        \\  same('html', e.outerHTML, '<div id="made' + i + '" class="a b" data-x="1" style="color: red;"></div>');
        \\  same('the other is untouched', f.outerHTML, '<div></div>');
        \\  e.append('text', f);
        \\  same('parent', f.parentNode, e);
        \\  doc.body.append(e);
        \\  same('connected', f.isConnected, true);
        \\  same('found', doc.getElementById('made' + i), e);
        \\  let heard = 0;
        \\  f.addEventListener('ping', () => heard++); e.addEventListener('ping', () => heard++);
        \\  f.dispatchEvent(new Event('ping', { bubbles: true }));
        \\  same('heard', heard, 2);
        \\  const shadow = make().attachShadow({ mode: 'open' });
        \\  shadow.innerHTML = '<slot></slot>';
        \\  same('host', shadow.host.shadowRoot, shadow);
        \\  same('clone', e.cloneNode(true).outerHTML, e.outerHTML);
        \\  e.remove();
        \\  same('removed', e.isConnected, false);
        \\  const moved = make(); moved.kept = i;
        \\  other.body.append(moved);
        \\  same('adopted', moved.ownerDocument, other);
        \\  same('adopted, the same object', other.body.lastChild.kept, i);
        \\  moved.innerHTML = '<b>in</b>';
        \\  same('content', moved.firstChild.textContent, 'in');
        \\  moved.remove();
        \\  const range = doc.createRange(); range.selectNodeContents(e);
        \\  same('range', range.toString(), 'text');
        \\}
        \\const kept = new Map();
        \\for (let i = 0; i < 200; i++) { const e = make(); e.number = i; kept.set(e, i); }
        \\globalThis.kept = kept;
        \\bad.length === 0 ? 'ok' : bad.slice(0, 12).join('; ')
    );
    try fixture.collect();
    try fixture.expectOk("let wrong = 0; for (const [e, i] of kept) if (e.number !== i || e.localName !== 'div') wrong++; wrong === 0 ? 'ok' : wrong + ' lost'");
}

test "a customized built-in of the name is made for its is value alone, and an element's registry is its document's now" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const bad = [];
        \\const same = (what, got, want) => { if (!Object.is(got, want)) bad.push(what + ': ' + String(got) + ' for ' + String(want)); };
        \\doc.createElement('div'); doc.createElement('div');
        \\let built = 0;
        \\class Mine extends HTMLDivElement { constructor() { super(); built++; } }
        \\customElements.define('my-div', Mine, { extends: 'div' });
        \\const plain = doc.createElement('div');
        \\same('a plain div', plain.constructor, HTMLDivElement);
        \\same('nothing built', built, 0);
        \\const mine = doc.createElement('div', { is: 'my-div' });
        \\same('mine', mine.constructor, Mine);
        \\same('built', built, 1);
        \\plain.setAttribute('is', 'my-div');
        \\doc.body.append(plain);
        \\same('never upgraded', plain.constructor, HTMLDivElement);
        \\// A document with no browsing context has no registry until it is given one.
        \\const d = document.implementation.createHTMLDocument('');
        \\for (let i = 0; i < 3; i++) same('no registry', d.createElement('div').customElementRegistry, null);
        \\const registry = new CustomElementRegistry();
        \\registry.initialize(d);
        \\for (let i = 0; i < 3; i++) same('its registry', d.createElement('div').customElementRegistry, registry);
        \\same('the page\'s own', doc.createElement('div').customElementRegistry, customElements);
        \\bad.length === 0 ? 'ok' : bad.join('; ')
    );
}

test "a DevTools client with the DOM domain open, in this Browser or another, turns nothing off" {
    if (!counts) return error.SkipZigTest;
    const probes = @import("dom").inspector_probes;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("doc.createElement('div'); doc.createElement('div'); 'ok'");
    // Every page a client drives has one for as long as the client is attached; none of its agents records each new node
    // (tests/devtools/node650_create_under_agent_test.zig: one that does).
    probes.agentEnabled();
    defer probes.agentDisabled();
    const before = try fixture.counter("direct_member_calls");
    try fixture.expectOk(comptime loopOf("if (doc.createElement('div')) k++;"));
    try testing.expect(try fixture.counter("direct_member_calls") - before >= nearly_all);
}

test "calls that say the same words are asked what they come to once" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    const before = try fixture.counter("maker_lookups");
    try fixture.expectOk(comptime loopOf("if (doc.createElement('div')) k++;"));
    // The receiver and the name, and each again if a collection came between.
    try testing.expect(try fixture.counter("maker_lookups") - before <= 6);
}

test "what one call's words came to is never the answer to another's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(
        \\globalThis.bad = [];
        \\globalThis.docs = [document, other, document.implementation.createHTMLDocument('')];
        \\globalThis.names = ['div', 'span', 'p', 'a', 'li'];
        \\for (const name of names) for (const d of docs) d.createElement(name);
        \\globalThis.calls = (from, to) => {
        \\  const same = (what, a, b) => { if (a !== b) bad.push(what); };
        \\  for (let i = from; i < to; i++) {
        \\    const name = names[(i * 7) % 5], d = docs[(i >> 1) % 3];
        \\    const made = d.createElement(name);
        \\    same('the name at ' + i, made.localName, name);
        \\    same('the document at ' + i, made.ownerDocument, d);
        \\    same('the realm at ' + i, Object.getPrototypeOf(made), (d === other ? frame.contentWindow : window)[made.constructor.name].prototype);
        \\    // The function of one realm on a document of another, after a call that said two of the three words.
        \\    const lent = create.call(d, name);
        \\    same('lent at ' + i, lent.ownerDocument, d);
        \\    // A name that is the same text and another String.
        \\    same('built at ' + i, d.createElement(name.slice(0, 1) + name.slice(1)).localName, name);
        \\  }
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 6).join('; ');
        \\};
        \\'ok'
    );
    // Between two of them a collection, which moves the words the last call said.
    inline for (0..10) |round| {
        try fixture.expectOk(std.fmt.comptimePrint("calls({d}, {d})", .{ round * 40, (round + 1) * 40 }));
        try fixture.collect();
    }
    // The realm of the last call ends, and its document stays with script: what it said is asked again, of a document that
    // makes nothing the short way any more.
    try fixture.expectOk(
        \\for (let i = 0; i < 5; i++) other.createElement('div');
        \\globalThis.kept = other;
        \\frame.remove();
        \\let after = 0;
        \\for (let i = 0; i < 5; i++) { try { if (kept.createElement('div').ownerDocument === kept) after++; } catch (e) { after++; } }
        \\for (let i = 0; i < 5; i++) if (document.createElement('div').ownerDocument === document) after++;
        \\after === 10 ? 'ok' : 'after ' + after
    );
}

test "a page that makes elements through young collections makes every one of them so" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("doc.createElement('div'); doc.createElement('div'); globalThis.many = () => { for (let i = 0; i < 90000; i++) doc.createElement('div'); return 'ok'; }; 'ok'");
    const before = try Calls.read(&fixture);
    try fixture.expectOk("many()");
    const made = (try Calls.read(&fixture)).since(before);
    errdefer std.debug.print("{d} direct, {d} binding entries\n", .{ made.direct, made.entries });
    try testing.expectEqual(@as(u64, 0), made.entries);
    try testing.expectEqual(@as(i64, 90000), made.direct);
}

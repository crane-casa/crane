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
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");

const Browser = browser_mod.Browser;
const isolated_worlds = browser_mod.isolated_worlds;

const page_url = "http://bind621.test/page.html";
const page =
    \\<!doctype html><html><head><title>direct members</title></head><body>
    \\<p>before</p><div id=a class=x><span>one</span>two<b>three</b></div><p>after</p></body></html>
;

const Fixture = struct {
    browser: *Browser,
    page: u64,

    fn start() !Fixture {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(page, .{ .base_url = page_url });
        var fixture: Fixture = .{ .browser = browser, .page = browser.hostTraversableId() orelse return error.NoPage };
        // `held` keeps every node's wrapper: a member whose result has none yet
        // is the generic callback's to answer.
        try fixture.expectOk(
            \\globalThis.el = document.getElementById('a');
            \\globalThis.doc = document;
            \\globalThis.span = el.firstChild;
            \\globalThis.text = span.firstChild;
            \\globalThis.held = [document];
            \\for (const n of held) held.push(...n.childNodes);
            \\globalThis.loose = document.createDocumentFragment();
            \\loose.append(Object.assign(document.createElement('i'), { id: 'in' }));
            \\held.push(loose, loose.firstChild);
            \\globalThis.get = (proto, name) => Object.getOwnPropertyDescriptor(proto, name).get;
            \\globalThis.throwsIn = (type, f) => { try { f(); return 'no throw'; } catch (e) { return e instanceof type ? '' : 'threw ' + e; } };
            \\'ok'
        );
        return fixture;
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
    }

    fn realm(self: *Fixture) !runtime.Context {
        return self.browser.traversableRealm(self.page) orelse error.NoRealm;
    }

    fn expectOkIn(target: runtime.Context, source: []const u8) !void {
        const answer = try engine.evaluateClassicScriptToString(target, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignoreReport });
        defer testing.allocator.free(answer);
        testing.expectEqualStrings("ok", answer) catch |err| {
            std.debug.print("script: {s}\n", .{source});
            return err;
        };
    }

    /// Run `source` in the page, which must answer "ok".
    fn expectOk(self: *Fixture, source: []const u8) !void {
        return expectOkIn(try self.realm(), source);
    }

    /// The adapter's diagnostics counter `name`, read in the page's realm.
    fn counter(self: *Fixture, comptime name: []const u8) !i64 {
        const Read = struct {
            value: i64 = -1,
            fn steps(data: ?*anyopaque) void {
                const read: *@This() = @ptrCast(@alignCast(data.?));
                const counters = engine.diagnosticCounters(testing.allocator) catch return;
                defer testing.allocator.free(counters);
                for (counters) |c| if (std.mem.eql(u8, c.name, name)) {
                    read.value = c.value;
                };
            }
        };
        var read: Read = .{};
        try engine.runInRealm(try self.realm(), Read.steps, &read);
        if (read.value < 0) return error.NoSuchCounter;
        return read.value;
    }

    /// The agent's binding entries so far (runtime.gc.TeardownProbe, a test
    /// build's count of `enterAlgorithm`: one per bracketed binding call).
    fn bindingEntries(self: *Fixture) !u64 {
        const agent = self.browser.getAgent() orelse return error.NoAgent;
        const queue = engine.deferredTeardownOf(agent) orelse return error.NoQueue;
        return queue.probe.binding_entries;
    }

    fn collect(self: *Fixture) !void {
        const Collect = struct {
            fn steps(data: ?*anyopaque) void {
                engine.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
            }
        };
        for (0..3) |_| try engine.runInRealm(try self.realm(), Collect.steps, self.browser.getAgent() orelse return error.NoAgent);
    }
};

fn ignoreReport(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

const counts = builtin.mode == .debug;

/// `body`, a statement that makes one member call and adds to `k` when it read
/// what it should, run 100 times; the script answers "ok" when all 100 did.
fn loopOf(comptime body: []const u8) []const u8 {
    return "(() => {\nlet k = 0;\nfor (let i = 0; i < 100; i++) { " ++ body ++ " }\nreturn k === 100 ? 'ok' : 'k=' + k;\n})()";
}

/// Every direct member, one call each: each is one count. codegen's list has
/// the same twenty-seven (a test below reads the interfaces).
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
    "if (span.id === '') k++;",
    "if (el.localName === 'div') k++;",
    "if (el.tagName === 'DIV') k++;",
    "if (el.getAttribute('id') === 'a') k++;",
    "if (el.getAttribute('none') === null) k++;",
    "if (el.getAttribute('') === null) k++;",
    "if (el.hasAttribute('class')) k++;",
    "if (!el.hasAttribute('none')) k++;",
    "if (doc.getElementById('a') === el) k++;",
    "if (doc.getElementById('none') === null) k++;",
    "if (doc.getElementById('') === null) k++;",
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
    "if (el.childNodes.length === 3) k++;",
    // A name to lowercase, a text the table does not keep, an argument to convert, one that is missing.
    "if (el.getAttribute('ID') === 'a') k++;",
    "if (el.hasAttribute('CLASS')) k++;",
    "if (el.getAttribute('a-name-of-more-than-thirty-two-bytes') === null) k++;",
    "if (doc.getElementById('an-id-of-more-than-thirty-two-bytes-in-all') === null) k++;",
    "if (el.getAttribute(7) === null) k++;",
    "if (el.getAttribute(null) === null) k++;",
    "if (el.getAttribute({ toString() { return 'id'; } }) === 'a') k++;",
    "try { el.getAttribute(); } catch (e) { k++; }",
    "try { el.hasAttribute(Symbol()); } catch (e) { k++; }",
    "try { get(Element.prototype, 'id').call(text); } catch (e) { k++; }",
    "try { Element.prototype.getAttribute.call(doc, 'id'); } catch (e) { k++; }",
    "try { Document.prototype.getElementById.call(el, 'a'); } catch (e) { k++; }",
    // A plain DocumentFragment keeps no ID map.
    "if (loose.getElementById('in') === loose.firstChild) k++;",
};

test "a call the direct path does not know never counts, and a direct member's own error is a TypeError" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // Reading `childNodes` and the getters makes no direct call either.
    inline for (generic_calls) |body| {
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(body));
        testing.expectEqual(before, try fixture.counter("direct_member_calls")) catch |err| {
            std.debug.print("call: {s}\n", .{body});
            return err;
        };
    }
}

test "a result with no wrapper yet is wrapped by the generic callback, once, and read from the node from then on" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.fresh = doc.createElement('div');
        \\fresh.innerHTML = '<i>x</i>';
        \\'ok'
    );
    const before = try fixture.counter("direct_member_calls");
    try fixture.expectOk("globalThis.kept = fresh.firstChild; kept.nodeName === 'I' ? 'ok' : 'wrong'");
    try testing.expectEqual(before, try fixture.counter("direct_member_calls"));
    try fixture.expectOk("fresh.firstChild === kept ? 'ok' : 'another wrapper'");
    try testing.expectEqual(before + 1, try fixture.counter("direct_member_calls"));
}

test "every direct member's answer is the tree's, for every kind of node" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The oracle is `childNodes` (a live list with an index of its own),
    // `getRootNode` and `compareDocumentPosition`: none is a direct member.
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
        \\let seen = 0;
        \\for (const root of [doc, xml, fragment, shadow, detached, template.content]) {
        \\  const all = [root];
        \\  for (const parent of all) {
        \\    seen++;
        \\    const children = [...parent.childNodes];
        \\    all.push(...children);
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
        \\    same(a.nodeName + ' contains ' + b.nodeName, a.contains(b), a === b || (a.compareDocumentPosition(b) & 16) !== 0);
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

test "an isolated world's wrappers take the generic callback, and each world gets its own node wrappers" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("el.mark = 'page'; span.mark = 'page'; 'ok'");
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_world__", false);
    const before = if (counts) try fixture.counter("direct_member_calls") else 0;
    try Fixture.expectOkIn(world,
        \\const e = document.getElementById('a');
        \\let k = 0;
        \\for (let i = 0; i < 100; i++) {
        \\  const child = e.firstChild;
        \\  k += e.nodeType + (child.mark === undefined && e.mark === undefined ? 1 : 0) + (e.contains(child) ? 1 : 0) + (child.parentNode === e ? 1 : 0) + (document.body.contains(e) ? 1 : 0);
        \\}
        \\k === 500 ? 'ok' : 'k=' + k
    );
    if (counts) try testing.expectEqual(before, try fixture.counter("direct_member_calls"));
    // The page's own members are answered from the node with a world in its
    // Browser: a main-world wrapper's member gives main-world wrappers.
    try fixture.expectOk("el.firstChild === span && el.firstChild.mark === 'page' && el.contains(span) ? 'ok' : 'wrong'");
    if (counts) try testing.expectEqual(before + 3, try fixture.counter("direct_member_calls"));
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

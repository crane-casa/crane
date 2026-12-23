//! What a node knows of its children for its childNodes list (dom.child_index) and its `children` (NodeBase.ChildFacts;
//! lane bind621, GitHub #621).
//!
//! `list.length` and `list[i]` ask the parent, which keeps its count and one child's place and moves both when a child of
//! its own is linked or unlinked (lane ins653, GitHub #653): a change anywhere else in the document leaves them. The rule
//! before was the document's tree version, which every change of the document moves: a loop over a list that set an
//! attribute per item counted the list again each time.
//!
//! A node's `children` collection has the same rule, with a count and a place of its own in the parent (GitHub #945).
//!
//! - what a list knows outlives an attribute, a text change, another node's children, an adoption of its node;
//! - it does not outlive one child linked or unlinked, however that came about;
//! - after any of them, in any order, the list is the tree.
//!
//! And the same byte's fact of a Document: whether it is an HTML document, which is what makes a tagName upper case.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

/// The page's element `#a`'s node.
fn nodeOf(fixture: *Fixture) !*dom.NodeBase {
    const context = fixture.browser.current_context orelse return error.NoPage;
    const document = context.document_instance orelse return error.NoDocument;
    const element = try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("a")) orelse return error.NoElement;
    return dom.instance_bridge.getNodeBase(element) orelse error.NoNode;
}

/// Each leaves #a's children as they are.
const elsewhere = [_][]const u8{
    "el.setAttribute('data-x', '1')",
    "el.removeAttribute('data-x')",
    "span.id = 'y'",
    "text.data = 'one more'",
    "span.append('t')",
    "span.innerHTML = '<i>1</i><i>2</i>'",
    "document.body.append(document.createElement('hr'))",
    "document.body.append(el)",
    "el.remove()",
    "document.implementation.createHTMLDocument().body.append(el)",
    "document.body.prepend(el)",
    "el.attachShadow({ mode: 'open' }).append('s')",
    "el.after(document.createElement('hr'))",
};

/// Each links or unlinks a child of #a, whose children are a span, a text and a b before it.
const of_its_own = [_][]const u8{
    "el.append('x')",
    "el.prepend(document.createElement('i'))",
    "el.insertBefore(document.createElement('i'), el.childNodes[1])",
    "el.firstChild.remove()",
    "el.lastChild.remove()",
    "el.removeChild(el.childNodes[1])",
    "el.replaceChild(document.createElement('i'), el.childNodes[1])",
    "el.replaceChildren('a', 'b')",
    "el.textContent = 'z'",
    "el.innerHTML = '<u></u><u></u>'",
    "el.append(...['a', 'b', 'c'].map((t) => document.createTextNode(t)))",
    "el.childNodes[1].splitText(1)",
    "el.normalize()",
    "document.body.append(el.firstChild)",
    "document.implementation.createHTMLDocument().adoptNode(el.firstChild)",
    "el.append(el.firstChild)",
    "el.insertAdjacentHTML('afterbegin', '<s></s>')",
    "span.before(document.createComment('c'))",
    "{ const r = document.createRange(); r.setStart(el, 1); r.setEnd(el, 2); r.deleteContents(); }",
    "{ const r = document.createRange(); r.setStart(el, 1); r.insertNode(document.createElement('i')); }",
    "{ const f = document.createDocumentFragment(); f.append('1', '2'); el.append(f); }",
};

/// Every index of #a's list, and one past it, against a walk of the links; and its length.
const check =
    \\globalThis.check = () => {
    \\  const walked = [];
    \\  for (let n = el.firstChild; n; n = n.nextSibling) walked.push(n);
    \\  for (const [name, kids, nodes] of [['childNodes', el.childNodes, walked], ['children', el.children, walked.filter((n) => n.nodeType === 1)]]) {
    \\    if (kids.length !== nodes.length) return name + ' length ' + kids.length + ', not ' + nodes.length;
    \\    for (let i = nodes.length; i >= 0; i--) if (kids[i] !== nodes[i]) return name + ' at ' + i;
    \\    for (let i = 0; i <= nodes.length; i++) if (kids.item(i) !== (nodes[i] ?? null)) return name + ' item ' + i;
    \\    if (kids.namedItem) for (const n of nodes) if (n.id && kids.namedItem(n.id) !== nodes.find((m) => m.id === n.id)) return name + ' named ' + n.id;
    \\  }
    \\  return 'ok';
    \\};
    \\check()
;

test "a childNodes list's count outlives every change but its own node's children, and is the tree after each" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // A parent of a few children is walked each time and keeps nothing.
    comptime std.debug.assert(dom.child_index.keep_above < 12);
    try fixture.expectOk("el.append(...'123456789012'); 'ok'");
    try fixture.expectOk(check);
    const node = try nodeOf(&fixture);
    inline for (elsewhere) |change| {
        errdefer std.debug.print("change: {s}\n", .{change});
        try fixture.expectOk("el.childNodes.length > 12 && el.children.length > 0 ? 'ok' : 'few'");
        const count: u32 = @intCast(node.childCount());
        try testing.expectEqual(@as(?u32, count), dom.child_index.keptLength(node));
        try testing.expect(dom.child_index.elements.keptLength(node) != null);
        try fixture.expectOk("{ " ++ change ++ "; } 'ok'");
        try testing.expectEqual(@as(?u32, count), dom.child_index.keptLength(node));
        try testing.expect(dom.child_index.elements.keptLength(node) != null);
        try fixture.expectOk("check()");
    }
}

test "a childNodes list forgets at every child linked or unlinked" {
    inline for (of_its_own) |change| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        errdefer std.debug.print("change: {s}\n", .{change});
        try fixture.expectOk(check);
        // Its cursor at the last child, and its length; its collection filled.
        try fixture.expectOk("el.childNodes[2] === el.lastChild && el.childNodes.length === 3 && el.children[1] === el.lastChild ? 'ok' : 'another page'");
        try fixture.expectOk("{ " ++ change ++ "; } check()");
    }
}

test "a list read between changes in any order is the tree" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(check);
    try fixture.expectOk(
        \\(() => {
        \\  let seed = 12345;
        \\  const random = (n) => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % n;
        \\  const nodes = [el, span];
        \\  const lists = nodes.map((n) => n.childNodes);
        \\  const changes = [
        \\    (p) => p.append(document.createElement('i')),
        \\    (p) => p.firstChild?.remove(),
        \\    (p) => p.insertBefore(document.createTextNode('t'), p.childNodes[random(4)] ?? null),
        \\    (p) => p.childNodes[random(4)]?.remove(),
        \\    (p) => p.setAttribute('data-n', random(9)),
        \\    (p) => { const c = p.childNodes[random(4)]; if (c) p.append(c); },
        \\    (p) => { if (p.childNodes.length > 12) p.replaceChildren('x', 'y'); },
        \\  ];
        \\  for (let step = 0; step < 600; step++) {
        \\    const at = random(2);
        \\    changes[random(changes.length)](nodes[at]);
        \\    // One of the two lists is read: what the other knew waits for a later step.
        \\    const which = random(2), walked = [];
        \\    for (let n = nodes[which].firstChild; n; n = n.nextSibling) walked.push(n);
        \\    const index = random(walked.length + 2);
        \\    if (random(2) && lists[which].length !== walked.length) return 'length at step ' + step;
        \\    if (lists[which][index] !== walked[index]) return index + ' at step ' + step;
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "a list made after an earlier one of its node was collected starts with nothing known" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // A node no test fixture list names: its first list is garbage once read.
    try fixture.expectOk("inner.append('1', '2'); inner.childNodes.length === 2 ? 'ok' : 'wrong'");
    for (0..3) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try fixture.collect();
        try fixture.expectOk("inner.append('3'); inner.childNodes[inner.childNodes.length - 1] === inner.lastChild && inner.childNodes[0] === inner.firstChild ? 'ok' : 'wrong'");
        try fixture.expectOk("inner.append(document.createElement('i')); inner.children[inner.children.length - 1] === inner.lastChild ? 'ok' : 'wrong'");
    }
}

test "a tagName is upper case in an HTML document alone, whatever made the document" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const html = 'http://www.w3.org/1999/xhtml';
        \\  const parsed = (type) => new DOMParser().parseFromString('<html xmlns="' + html + '"><body><a/></body></html>', type);
        \\  const xml = document.implementation.createDocument(html, 'html', null);
        \\  const documents = [
        \\    ['page', document, true],
        \\    ['createHTMLDocument', document.implementation.createHTMLDocument(), true],
        \\    ['createDocument', xml, false],
        \\    ['new Document', new Document(), false],
        \\    ['a parsed HTML document', parsed('text/html'), true],
        \\    ['a parsed XML document', parsed('application/xhtml+xml'), false],
        \\    ['a clone of the page', document.cloneNode(), true],
        \\    ['a clone of an XML document', xml.cloneNode(true), false],
        \\    ['a template\'s in the page', document.createElement('template').content.ownerDocument, true],
        \\    ['a template\'s in an XML document', xml.createElementNS(html, 'template').content.ownerDocument, false],
        \\  ];
        \\  for (const [name, from, upper] of documents) {
        \\    const made = from.createElementNS(html, 'a'), other = from.createElementNS('urn:x', 'p:a');
        \\    for (let i = 0; i < 3; i++) {
        \\      if (made.tagName !== (upper ? 'A' : 'a')) return name + ': ' + made.tagName;
        \\      if (other.tagName !== 'p:a') return name + ': ' + other.tagName;
        \\    }
        \\    for (const [to_name, to, to_upper] of documents) {
        \\      to.adoptNode(made);
        \\      if (made.tagName !== (to_upper ? 'A' : 'a')) return name + ' into ' + to_name + ': ' + made.tagName;
        \\    }
        \\  }
        \\  return 'ok';
        \\})()
    );
}

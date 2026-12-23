//! GitHub #653 (lane ins653): a tree that comes from another document - every template a page clones into itself does, for a
//! template's contents are an inert document's - is adopted in one walk, and the two documents' books are given once for all
//! its nodes that take along nothing but themselves (dom.mutation adoptTree). Counted here by the moves of each document's
//! tree version, which was one a node; and what every node, its registry, its Attr nodes, its kind's steps and a custom
//! element's callback have after it is what they had.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;

/// The nodes that name the document `document` evaluates to, and its tree version.
const Books = struct {
    nodes: u32,
    version: u64,

    fn of(page: h.Page, document: []const u8) !Books {
        const node = try page.node(document);
        const counts = dom.refcount.countsOfDocumentNode(node) orelse return error.NoCounts;
        return .{ .nodes = counts.referencing_nodes, .version = dom.refcount.treeVersion(node.instance()).? };
    }
};

fn booksAreGivenOnce() !void {
    const page = try h.Page.open();
    defer page.close();
    // Eight nodes in the last child: main, p, its text, b, its text, i, a comment and a text.
    try page.run(
        \\globalThis.tpl = document.createElement('template');
        \\tpl.innerHTML = '<header><slot name=title></slot></header><main class=k id=m><p>one<b data-x=1>two</b></p><i></i><!--c-->end</main>';
        \\globalThis.copy = tpl.content.cloneNode(true); globalThis.inert = copy.ownerDocument;
        \\if (inert === document) throw new Error('the contents are not of an inert document');
    );
    const from = try Books.of(page, "inert");
    const to = try Books.of(page, "document");
    try page.run("globalThis.main = document.adoptNode(copy.lastChild);");
    const left = try Books.of(page, "inert");
    const came = try Books.of(page, "document");
    try testing.expectEqual(from.nodes - 8, left.nodes);
    try testing.expectEqual(to.nodes + 8, came.nodes);
    // The removal from the copy moves the inert document's too.
    try testing.expectEqual(from.version + 2, left.version);
    try testing.expectEqual(to.version + 1, came.version);
    try page.run(
        \\const all = document.createTreeWalker(main); let n = 1;
        \\while (all.nextNode()) n++;
        \\const nodes = [main]; all.currentNode = main; while (all.nextNode()) nodes.push(all.currentNode);
        \\if (n !== 8 || !nodes.every((e) => e.ownerDocument === document)) throw new Error('a node kept the inert document');
        \\if (!nodes.every((e) => e.nodeType !== 1 || e.customElementRegistry === customElements)) throw new Error('an element has not the registry of its document');
        \\document.body.append(main);
        \\if (document.getElementById('m') !== main || main.querySelector('[data-x]').textContent !== 'two') throw new Error('the tree is not in the document');
        \\main.remove(); globalThis.main = null; globalThis.copy = null;
    );
}

test "a tree of plain nodes is adopted with one move of each document's version, and its nodes counted where they are" {
    try h.onFreshThread(booksAreGivenOnce);
}

fn whatEveryNodeHas() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.heard = [];
        \\customElements.define('x-heard', class extends HTMLElement { adoptedCallback(from, to) { heard.push(this.id, from === globalThis.from, to === globalThis.to); } });
        \\const scoped = new CustomElementRegistry(); scoped.define('x-scoped', class extends HTMLElement {});
        \\const S = 'http://www.w3.org/2000/svg';
        \\globalThis.build = (doc) => {
        \\  const root = doc.createElement('section');
        \\  root.innerHTML = '<p id=a>text<b title=t>bold</b></p><div id=host><u>slotted</u></div><template><q>in</q><template><s>deep</s></template></template><img alt=x><input type=image><svg><use href="#a"></use><image></image><g></g></svg><!--comment--><table background="x.png"><tr><td>cell</td></tr></table>';
        \\  root.querySelector('b').getAttributeNode('title').mark = 'attr';
        \\  root.querySelector('p').style.color = 'red';
        \\  root.querySelector('u').addEventListener('click', () => {});
        \\  const shadow = root.querySelector('#host').attachShadow({ mode: 'open' }); shadow.innerHTML = '<slot></slot><em id=in>shadow</em>';
        \\  const heard = document.createElement('x-heard'); heard.id = 'first'; root.append(heard);
        \\  const below = document.createElement('x-heard'); below.id = 'second'; shadow.append(below);
        \\  const own = document.createElement('div', { customElementRegistry: scoped }); own.id = 'own'; own.append(doc.createElement('i')); root.append(own);
        \\  return root;
        \\};
        \\globalThis.nodesOf = (root) => { const list = []; const walk = (n) => { list.push(n); if (n.shadowRoot) walk(n.shadowRoot); for (const c of n.childNodes) walk(c); }; walk(root); return list; };
        \\globalThis.registryOf = (n) => n.customElementRegistry === scoped ? 'scoped' : n.customElementRegistry === customElements ? 'global' : n.customElementRegistry === null ? 'none' : 'other';
        \\globalThis.check = (root, doc, registry, inertOf) => {
        \\  for (const n of nodesOf(root)) {
        \\    if (n.ownerDocument !== doc) throw new Error(n.nodeName + ' has another document');
        \\    if (n.nodeType === 1) for (const a of n.attributes) if (a.ownerDocument !== doc) throw new Error('an attribute of ' + n.nodeName + ' has another document');
        \\    if ('customElementRegistry' in n && n.parentNode?.id !== 'own' && registryOf(n) !== (n.id === 'own' ? 'scoped' : registry)) throw new Error((n.id || n.nodeName) + ' has the registry ' + registryOf(n) + ', not ' + registry);
        \\    if (n.localName === 'template') { const inert = inertOf(n); if (nodesOf(n.content).some((c) => c.ownerDocument !== inert)) throw new Error('a template\'s contents have another document'); }
        \\  }
        \\  if (root.querySelector('b').getAttributeNode('title').mark !== 'attr') throw new Error('an Attr node was made again');
        \\};
        \\const probe = document.createElement('template');
        \\globalThis.windowless = document.implementation.createHTMLDocument('w');
        \\const theirs = windowless.createElement('template');
        \\globalThis.inerts = new Map([[document, probe.content.ownerDocument], [windowless, theirs.content.ownerDocument]]);
    );
    // From the page to a document with no window, whose elements have no registry, and back. (An element with no registry
    // takes its parent's: the one below `own`, whose registry is scoped, is left out.)
    try page.run("globalThis.root = build(document); check(root, document, 'global', () => inerts.get(document)); 0;");
    try page.run("globalThis.from = document; globalThis.to = windowless; windowless.adoptNode(root); check(root, windowless, 'none', () => inerts.get(windowless));");
    try page.run("if (heard.splice(0).join() !== 'second,true,true,first,true,true') throw new Error('adoptedCallback'); globalThis.from = windowless; globalThis.to = document; document.adoptNode(root); check(root, document, 'global', () => inerts.get(document));");
    try page.run("if (heard.splice(0).join() !== 'second,true,true,first,true,true') throw new Error('adoptedCallback'); document.body.append(root); check(root, document, 'global', () => inerts.get(document)); root.remove();");
    // A tree with no node that is plain, one with a plain root alone, and text alone.
    try page.run(
        \\for (const make of [() => document.createElement('x-heard'), () => document.createElement('p'), () => document.createTextNode('t'), () => document.createComment('c'), () => document.createDocumentFragment()]) {
        \\  const n = make(); windowless.adoptNode(n); if (n.ownerDocument !== windowless) throw new Error('document of ' + n.nodeName);
        \\  windowless.body?.append(n); document.body.append(n.nodeType === 11 ? 'nothing' : n); if (n.nodeType !== 11 && !n.isConnected) throw new Error('place of ' + n.nodeName);
        \\}
        \\globalThis.root = null;
    );
    try page.collect();
}

test "every node of an adopted tree names its new document, with its registry, attributes, contents and callbacks as adopt gives them" {
    try h.onFreshThread(whatEveryNodeHas);
}

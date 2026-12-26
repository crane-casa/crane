//! Lane ins653 (GitHub #653): a direct insertion goes into a shadow root too, with slots among the nodes that come: the line every
//! web component has, `this.attachShadow({ mode: 'open' }).appendChild(document.importNode(template.content, true))`. The slot
//! steps are "insert"'s own, 7.4 to 7.6, by the same function and at the same place (dom.mutation insertionSlotSteps).
//!
//! The first test counts that the direct path engaged, and that what goes from a shadow root, and all of a tree that assign()
//! fills, is the generic member's. The second runs the same components in two documents, one of which never takes the direct
//! path, and compares what a page can read of the slots: each slot's assigned nodes and flattened ones, each child's slot, the
//! `slotchange` events in their order, and the text as it is laid out in the flattened tree.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const Direct = struct { []const u8, i64 };

const direct = [_]Direct{
    // A fragment with a slot in it, one node with a slot under it, a slot alone, and nodes with none.
    .{ "const r = doc.createElement('div').attachShadow({ mode: 'open' }), f = doc.createDocumentFragment(); f.append(model.cloneNode(true)); r.append(f); if (r.firstChild.lastChild.localName === 'slot' && !f.firstChild) k++;", 3 },
    // What every web component does.
    .{ "const h = doc.createElement('div'); h.append(doc.createElement('i')); h.attachShadow({ mode: 'open' }).appendChild(card.content.cloneNode(true)); const s = h.shadowRoot.lastChild.lastChild; if (h.firstChild.assignedSlot === s && s.ownerDocument === doc && h.shadowRoot.childNodes.length === 2) k++;", 3 },
    .{ "const h = doc.createElement('div'), r = h.attachShadow({ mode: 'open' }); h.append(doc.createElement('i')); const n = model.cloneNode(true); r.appendChild(n); if (h.firstChild.assignedSlot === n.lastChild && n.lastChild.assignedNodes()[0] === h.firstChild) k++;", 3 },
    .{ "const h = doc.createElement('div'), r = h.attachShadow({ mode: 'closed' }); r.prepend(doc.createElement('slot')); h.append('text'); if (r.firstChild.assignedNodes()[0] === h.firstChild && h.firstChild.assignedSlot === null) k++;", 3 },
    .{ "const r = doc.createElement('div').attachShadow({ mode: 'open' }); r.append(doc.createElement('b')); r.insertBefore(doc.createTextNode('t'), r.firstChild); if (r.childNodes.length === 2 && r.innerHTML === 't<b></b>') k++;", 3 },
    // In the document, under an element of the shadow tree, and moved from one place in it to another.
    .{ "const n = model.cloneNode(true); shown.append(n); if (n.isConnected && n.getRootNode() === shown && shown.lastChild === n) k++;", 1 },
};

const generic = [_]Direct{
    // What goes from a shadow root, or takes a slot out of its tree.
    .{ "const r = doc.createElement('div').attachShadow({ mode: 'open' }), n = doc.createElement('b'); r.append(n); n.remove(); if (!r.firstChild) k++;", 2 },
    .{ "const h = doc.createElement('div'), r = h.attachShadow({ mode: 'open' }); h.append(doc.createElement('i')); r.append(doc.createElement('p')); r.firstChild.append(model.cloneNode(true)); const s = r.querySelector('slot'), there = h.firstChild.assignedSlot === s; r.firstChild.firstChild.remove(); if (there && h.firstChild.assignedSlot === null && s.assignedNodes().length === 0) k++;", 4 },
    .{ "const r = doc.createElement('div').attachShadow({ mode: 'open' }); r.append(doc.createElement('b')); r.replaceChildren(doc.createElement('i')); if (r.firstChild.localName === 'i' && r.childNodes.length === 1) k++;", 2 },
    // assign() says who has whom.
    .{ "const h = doc.createElement('div'), r = h.attachShadow({ mode: 'open', slotAssignment: 'manual' }); r.append(doc.createElement('slot')); r.append(doc.createElement('b')); if (r.childNodes.length === 2) k++;", 1 },
    // A host in its own shadow root. The paragraph takes it by the direct path.
    .{ "const h = doc.createElement('div'), r = h.attachShadow({ mode: 'open' }); let threw = 0; try { r.append(h); } catch (e) { if (e.name === 'HierarchyRequestError') threw++; } const box = doc.createElement('p'); box.append(h); try { r.append(box); } catch (e) { if (e.name === 'HierarchyRequestError') threw++; } if (threw === 2 && !r.firstChild) k++;", 2 },
    // The contents of a template, which have a host too.
    .{ "const t = doc.createElement('template'), n = t.content.ownerDocument.createElement('b'); t.content.append(n); if (t.content.firstChild === n) k++;", 0 },
};

fn expectWrites(fixture: *Fixture, comptime cases: []const Direct) !bool {
    var right = true;
    inline for (cases) |case| right = try wrote(fixture, case) and right;
    return right;
}

/// attachShadow() is a direct member too, once the shape of its options is known (ins653_direct_attach_test.zig): at the second call with
/// them, and until a collection, which comes when it comes - or until another shape takes its place. There are four (v8_wrapper.cpp
/// `DictionaryType::kShapes`), and an address in the engine's heap says which one a shape has: so a case is taught the shape of its own
/// options, and no other.
fn known(comptime case: []const u8) []const u8 {
    @setEvalBranchQuota(20_000);
    const options = if (std.mem.indexOf(u8, case, "slotAssignment") != null) "{ mode: 'open', slotAssignment: 'manual' }" else "{ mode: 'open' }";
    return "for (let i = 0; i < 3; i++) doc.createElement('div').attachShadow(" ++ options ++ "); 'ok'";
}

fn collections(fixture: *Fixture) !i64 {
    return try fixture.counter("minor_gc_count") + try fixture.counter("full_gc_count");
}

fn wrote(fixture: *Fixture, comptime case: Direct) !bool {
    const collected = try collections(fixture);
    try fixture.expectOk(comptime known(case[0]));
    const before = try fixture.counter("direct_writes");
    fixture.expectOk(comptime loopOf(case[0])) catch |err| {
        std.debug.print("  of ({s}): {s}\n", .{ @errorName(err), case[0] });
        return false;
    };
    const made = try fixture.counter("direct_writes") - before;
    // The generic callback's: one after each collection.
    const learned = if (comptime std.mem.indexOf(u8, case[0], "attachShadow(") != null) try collections(fixture) - collected else 0;
    const right = made <= case[1] * 100 and made >= case[1] * 100 - learned;
    if (!right) std.debug.print("{d} direct changes, not {d}, and {d} collections: {s}\n", .{ made, case[1] * 100, learned, case[0] });
    return right;
}

test "a node that comes to a shadow root comes by the direct path, a slot too; one that goes does not" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.model = doc.createElement('p'); model.innerHTML = 'before <slot></slot>';
        \\globalThis.card = doc.createElement('template'); card.innerHTML = '<h2>Title</h2><p>before <slot></slot></p>';
        \\globalThis.shown = doc.body.appendChild(doc.createElement('section')).attachShadow({ mode: 'open' });
        \\'ok'
    );
    const right = try expectWrites(&fixture, &direct);
    try testing.expect(try expectWrites(&fixture, &generic) and right);
}

/// The components, each made in the document `d` and its shadow root filled by the members a direct path answers. `out` is what
/// the page reads of them, `heard` the `slotchange` events, by the names given to the nodes.
const components =
    \\globalThis.docs = [0, 1].map(() => document.body.appendChild(document.createElement('iframe')).contentDocument);
    \\globalThis.heard = [[], []]; globalThis.roots = [[], []];
    \\globalThis.called = (n) => n === null || n === undefined ? String(n) : n.nodeType === 3 ? '"' + n.data + '"' : n.localName + (n.id ? '#' + n.id : '');
    \\// The text in the order the flattened tree has it.
    \\globalThis.flat = (n) => n.nodeType === 3 ? n.data : n.localName === 'slot' && n.assignedNodes().length ? '[' + n.assignedNodes().map(flat).join('') + ']' : [...(n.shadowRoot ?? n.closedRoot ?? n).childNodes].map(flat).join('');
    \\globalThis.build = (at, connected, adopted) => {
    \\  const d = docs[at], bodies = [];
    \\  const parts = (html) => { const t = d.createElement('template'); t.innerHTML = html; return adopted ? t.content.cloneNode(true) : d.importNode(t.content, true); };
    \\  const component = (label, light, mode = 'open') => {
    \\    const host = d.createElement('div'); host.id = label; if (connected) d.body.append(host);
    \\    host.innerHTML = light; const root = host.attachShadow({ mode }); if (mode === 'closed') host.closedRoot = root;
    \\    root.addEventListener('slotchange', (e) => heard[at].push(label + ':' + called(e.target) + '=' + e.target.assignedNodes().map(called).join('+')));
    \\    roots[at].push([label, host, root]); return [host, root];
    \\  };
    \\  const light = '<b id=b1>1</b><i id=i1 slot=a>2</i>text<u id=u1 slot=a>3</u><s id=s1 slot=none>4</s>';
    \\  { // The whole template at once, the children there before.
    \\    const [, root] = component('before', light); root.appendChild(parts('<p id=p1>head <slot name=a id=sa></slot></p><slot id=sd></slot>tail')); }
    \\  { // The children come later, one at a time.
    \\    const [host, root] = component('later', ''); root.appendChild(parts('<p id=p1><slot name=a id=sa>none</slot></p><slot id=sd>none</slot>'));
    \\    for (const n of [...parts(light).childNodes]) host.append(n); }
    \\  { // Two slots of one name: the second comes after the first, then one before both, then one under a node.
    \\    const [, root] = component('after', light); root.append(Object.assign(d.createElement('slot'), { name: 'a', id: 'first' }));
    \\    root.append(Object.assign(d.createElement('slot'), { name: 'a', id: 'second' })); root.prepend(Object.assign(d.createElement('slot'), { name: 'a', id: 'zeroth' }));
    \\    root.prepend(parts('<p><slot name=a id=deepest>x</slot></p>')); root.append(parts('<slot name=a id=last></slot><slot id=sd></slot><slot id=se></slot>')); }
    \\  { // A slot in the fallback of another, which comes at once, and one put into it later.
    \\    const [, root] = component('fallback', light); root.append(parts('<slot name=x id=outer>x <slot name=a id=inner>y</slot></slot>'));
    \\    root.firstChild.append(Object.assign(d.createElement('slot'), { id: 'more' })); root.firstChild.prepend('fall ');
    \\    root.querySelector('#inner').append(Object.assign(d.createElement('em'), { id: 'e1' })); }
    \\  { // An empty slot gets fallback content ("insert" step 7.5), and one that has nodes gets some too.
    \\    const [, root] = component('empty', light); root.append(Object.assign(d.createElement('slot'), { name: 'x', id: 'sx' })); root.append(Object.assign(d.createElement('slot'), { name: 'a', id: 'sa' }));
    \\    root.firstChild.append('filled'); root.lastChild.append('unseen'); root.firstChild.append(parts('<b>bold</b> and more')); }
    \\  { const [host, root] = component('closed', light, 'closed'); root.append(parts('<slot name=a id=sa></slot><p><slot id=sd></slot></p>')); host.append(Object.assign(d.createElement('q'), { id: 'q1', slot: 'a' })); }
    \\  { // Markup makes the shadow root; more comes to it.
    \\    const box = d.createElement('div'); if (connected) d.body.append(box);
    \\    box.setHTMLUnsafe('<div id=declared><template shadowrootmode=open><p><slot name=a id=sa></slot></p></template>' + light + '</div>');
    \\    const host = box.firstChild, root = host.shadowRoot; root.addEventListener('slotchange', (e) => heard[at].push('declared:' + called(e.target) + '=' + e.target.assignedNodes().map(called).join('+')));
    \\    roots[at].push(['declared', host, root]); root.append(parts('<slot id=sd></slot>')); root.firstChild.prepend(Object.assign(d.createElement('slot'), { name: 'a', id: 'sb' })); }
    \\  { // A slot of the host's own shadow tree is a child of a host inside it.
    \\    const [, root] = component('outside', light); root.append(parts('<div id=in><slot name=a id=sa slot=y></slot><slot id=sd></slot></div>'));
    \\    const nested = root.firstChild.attachShadow({ mode: 'open' }); nested.addEventListener('slotchange', (e) => heard[at].push('nested:' + called(e.target) + '=' + e.target.assignedNodes({ flatten: true }).map(called).join('+')));
    \\    roots[at].push(['nested', root.firstChild, nested]); nested.append(parts('<slot id=n1></slot><slot name=y id=n2></slot>')); }
    \\};
    \\globalThis.read = (at) => {
    \\  const out = [];
    \\  for (const [label, host, root] of roots[at]) {
    \\    out.push(label + ': ' + root.innerHTML, label + ': ' + flat(host));
    \\    for (const s of root.querySelectorAll('slot')) out.push(label + ' ' + called(s) + ': ' + s.assignedNodes().map(called).join('+') + ' | ' + s.assignedNodes({ flatten: true }).map(called).join('+') + ' | ' + s.assignedElements().map(called).join('+'));
    \\    for (const n of host.childNodes) out.push(label + ' ' + called(n) + ': ' + called(n.assignedSlot));
    \\  }
    \\  return out;
    \\};
    \\globalThis.compare = () => {
    \\  const [a, b] = [read(0), read(1)], bad = [];
    \\  if (a.length !== b.length || a.length < 60) bad.push(a.length + ' lines for ' + b.length);
    \\  a.forEach((x, i) => { if (x !== b[i]) bad.push(x + '  for  ' + b[i]); });
    \\  if (heard[0].join(', ') !== heard[1].join(', ')) bad.push(heard[0].join(', ') + '\n  for\n' + heard[1].join(', '));
    \\  return bad.length ? bad.slice(0, 6).join('\n') : 'ok';
    \\};
    \\'ok'
;

/// `given`: whether a document holds the hosts, and whether their contents are adopted as they come - a clone of a template's
/// contents - or are the page's already, `importNode`'s.
fn compareComponents(comptime given: []const u8) !void {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(components);
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    try fixture.expectOk("build(0, " ++ given ++ "); 'ok'");
    const made = if (counts) try fixture.counter("direct_writes") else 0;
    {
        const generic_only = dom.node_steps.overrideDirectForTest(false);
        defer generic_only.restore();
        try fixture.expectOk("build(1, " ++ given ++ "); 'ok'");
    }
    if (counts) {
        errdefer std.log.err("{d} direct changes", .{made - before});
        try testing.expect(made - before > 20);
        try testing.expectEqual(made, try fixture.counter("direct_writes"));
    }
    // The events are a microtask's, which ran as each script ended.
    try fixture.expectOk("heard[0].length > 10 ? 'ok' : 'only ' + heard[0]");
    try fixture.expectOk("compare()");
    // What has them now changes: a child goes, one gets another name, a slot goes with what it has.
    inline for (.{ "0", "1" }) |at| {
        const generic_only = dom.node_steps.overrideDirectForTest(at[0] == '0');
        defer generic_only.restore();
        try fixture.expectOk("heard[" ++ at ++ "].length = 0; for (const [label, host, root] of roots[" ++ at ++ "]) { host.lastChild?.remove(); if (host.firstElementChild) host.firstElementChild.slot = 'a'; root.querySelector('slot[name=a]')?.remove(); root.append(docs[" ++ at ++ "].createElement('slot')); } 'ok'");
    }
    try fixture.expectOk("compare()");
}

test "components filled by the direct path have the slots, the assigned nodes and the events that the generic members give them" {
    try compareComponents("true, false");
    try compareComponents("true, true");
}

test "and so have components that no document holds" {
    try compareComponents("false, false");
    try compareComponents("false, true");
}

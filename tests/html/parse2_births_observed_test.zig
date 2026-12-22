//! parse2 (GitHub #651, [ruling parse2-50]): the nodes of a list the fast fragment parser scans are
//! made and linked as one list (html.parser_construction.Births). For everything that can watch a
//! tree they are what one node at a time gives: a custom element's reactions, a MutationObserver's
//! records, a slot's nodes and its slotchange, a live range's boundary points, a NodeIterator's
//! reference. Where one of them would see each node by itself, the list leaves the short way.
//!
//! - Four hundred random sink calls run twice, in two trees that start the same: once as a list, and
//!   once with each node created and appended by itself, which is what Crane does while a DOM agent
//!   of the DevTools protocol records something of every new node (dom.inspector_probes
//!   .recordsNewNodes). After each call everything script can see of the two trees is the same text.
//! - Each of the five by itself, with what the standards say it sees.
//! - The parser's own current node may be one script took out of the document and watches, or a
//!   shadow host: its nodes go in one at a time there.
//! - No fact of a page that stays true for good takes the lists away ([ruling ins653-46]): the same
//!   calls link as many nodes on a page somebody works in as on a new one. A DOM agent open takes them
//!   from the sinks as little; what the parser puts straight into the document it is told node by node.
//! - A sink's markup is the call's own argument, read where the binding has it: a collection in the
//!   middle of the parse, when nothing but the call holds the string, takes none of it
//!   ([ruling parse2-53]).
//!
//! The page is a real Browser's (native_read_page), on std.testing.allocator.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const engine = @import("engine");
const runtime = @import("runtime");
const native_read_page = @import("native_read_page.zig");

const Page = native_read_page.Page;

/// `source`'s value as a string, the test's to free.
fn text(page: Page, source: []const u8) ![]u8 {
    return page.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
}

fn run(page: Page, source: []const u8) !void {
    const held = try page.browser.evaluateScript(source);
    held.release();
}

fn expectText(page: Page, expected: []const u8, source: []const u8) !void {
    const found = try text(page, source);
    defer testing.allocator.free(found);
    try testing.expectEqualStrings(expected, found);
}

/// How many nodes the engine linked as a list's while `body` ran.
fn linksOf(page: Page, source: []const u8) !u64 {
    var links: u64 = 0;
    const counting = dom.mutation.cloned_appends.overrideForTest(&links);
    defer counting.restore();
    try run(page, source);
    return links;
}

/// A DOM agent of the page's Browser that tells nobody anything, and says whether it records
/// something of each new node (DOM.setNodeStackTracesEnabled).
const Agent = struct {
    sink: *Sink,
    before: Sink,

    const Sink = dom.inspector_probes.Sink;
    const VTable = dom.inspector_probes.VTable;

    fn begin(page: Page, records: bool) !Agent {
        const sink = try runtime.BrowserScope.ofInstance(page.document).table(.inspector_probes, Sink);
        const self: Agent = .{ .sink = sink, .before = sink.* };
        sink.set(sink, if (records) &recording else &listening);
        dom.inspector_probes.agentEnabled();
        return self;
    }

    fn end(self: Agent) void {
        dom.inspector_probes.agentDisabled();
        self.sink.* = self.before;
    }

    const recording = tableOf(true);
    const listening = tableOf(false);

    fn tableOf(comptime records: bool) VTable {
        var table: VTable = undefined;
        for (@typeInfo(VTable).@"struct".field_names) |name| {
            if (@FieldType(VTable, name) == *const fn (*anyopaque, *runtime.Instance) void) @field(table, name) = &told;
        }
        table.did_modify_dom_attr = &toldOfAttribute;
        table.did_push_shadow_root = &toldOfShadow;
        table.flush_slot_distribution = &toldOfRead;
        table.style_element_created = &toldOfStyle;
        table.force_pseudo_state = &forces;
        if (@hasField(VTable, "records_new_nodes")) table.records_new_nodes = if (records) &yes else &no;
        return table;
    }

    fn told(_: *anyopaque, _: *runtime.Instance) void {}
    fn toldOfAttribute(_: *anyopaque, _: *runtime.Instance, _: dom.inspector_probes.AttributeName, _: ?[]const u8) void {}
    fn toldOfShadow(_: *anyopaque, _: *runtime.Instance, _: *runtime.Instance) void {}
    fn toldOfRead(_: *anyopaque, _: *runtime.Instance, _: bool) void {}
    fn toldOfStyle(_: *anyopaque, _: *runtime.Instance, _: u32, _: u32) void {}
    fn forces(_: *anyopaque, _: *runtime.Instance, _: dom.inspector_probes.ForcedPseudo) bool {
        return false;
    }
    fn yes(_: *anyopaque) bool {
        return true;
    }
    fn no(_: *anyopaque) bool {
        return false;
    }
};

// ============================================================================
// The two trees
// ============================================================================

const worlds =
    \\customElements.define('x-a', class extends HTMLElement {
    \\  constructor() { super(); this.at = 'made'; }
    \\  connectedCallback() { note(this, 'connected'); }
    \\  disconnectedCallback() { note(this, 'disconnected'); }
    \\  static observedAttributes = ['title'];
    \\  attributeChangedCallback(name, old, value) { note(this, name + ' ' + old + '>' + value); }
    \\});
    \\customElements.define('x-li', class extends HTMLLIElement { connectedCallback() { note(this, 'built-in connected'); } }, { extends: 'li' });
    \\let current = null;
    \\const note = (element, what) => { if (current) current.log.push(element.localName + ' ' + what); };
    \\class World {
    \\  constructor() {
    \\    this.log = []; this.seed = 77; this.ranges = []; this.iterators = []; this.states = [];
    \\    const root = this.root = document.createElement('div');
    \\    document.body.append(root);
    \\    root.innerHTML = '<section><ul><li>a</li><li>b</li></ul><p>one <b>two</b> three</p><div></div></section><table><tbody><tr><td>1</td></tr></tbody></table><dl><dt>d</dt></dl>';
    \\    this.host = document.createElement('article');
    \\    this.host.append('light');
    \\    this.shadow = this.host.attachShadow({ mode: 'open' });
    \\    this.shadow.innerHTML = '<h2><slot name="s">fallback</slot></h2><p><slot>more</slot></p><div></div>';
    \\    this.shadow.addEventListener('slotchange', (e) => this.log.push('slotchange ' + (e.target.name || '-')));
    \\    root.append(this.host);
    \\    this.template = document.createElement('template');
    \\    root.append(this.template);
    \\    this.items = root.getElementsByTagName('li');
    \\    this.observer = new MutationObserver(() => {});
    \\    this.watch();
    \\  }
    \\  watch() {
    \\    const all = { childList: true, subtree: true, attributes: true, attributeOldValue: true, characterData: true, characterDataOldValue: true };
    \\    this.observer.observe(this.root, all); this.observer.observe(this.shadow, all); this.observer.observe(this.template.content, all);
    \\  }
    \\  next() { let s = this.seed; s ^= s << 13; s >>>= 0; s ^= s >>> 17; s ^= s << 5; s >>>= 0; return this.seed = s; }
    \\  pick(list) { return list[this.next() % list.length]; }
    \\  elements() { return [...this.root.querySelectorAll('*'), ...this.shadow.querySelectorAll('*')]; }
    \\  // Where a node is, by the indexes on the way from a root of this world.
    \\  path(node) {
    \\    if (!node) return '-';
    \\    let at = node, way = '';
    \\    while (at.parentNode) { way = '/' + [...at.parentNode.childNodes].indexOf(at) + way; at = at.parentNode; }
    \\    if (at === document) { let r = this.root, base = ''; while (r.parentNode) { base = '/' + [...r.parentNode.childNodes].indexOf(r) + base; r = r.parentNode; } return way.startsWith(base) ? 'root' + way.slice(base.length) : 'page' + way; }
    \\    return (at === this.shadow ? 'shadow' : at === this.template.content ? 'template' : 'gone:' + this.html(at)) + way;
    \\  }
    \\  html(node) { return node.nodeType === 1 ? node.outerHTML : node.nodeType === 3 ? JSON.stringify(node.data) : node.nodeName; }
    \\  state() {
    \\    const records = this.observer.takeRecords().map((r) => [r.type, this.path(r.target), '+' + [...r.addedNodes].map((n) => this.html(n)), '-' + [...r.removedNodes].map((n) => this.html(n)), this.path(r.previousSibling), this.path(r.nextSibling), r.attributeName, r.oldValue].join(' '));
    \\    const slots = [...this.shadow.querySelectorAll('slot')].map((s) => s.name + ':' + s.assignedNodes().map((n) => this.path(n)) + ':' + s.assignedNodes({ flatten: true }).length);
    \\    const ranges = this.ranges.map((r) => this.path(r.startContainer) + '@' + r.startOffset + '..' + this.path(r.endContainer) + '@' + r.endOffset);
    \\    const iterators = this.iterators.map((i) => this.path(i.referenceNode) + (i.pointerBeforeReferenceNode ? '<' : '>'));
    \\    const ids = ['i0', 'i1', 'i2'].map((id) => this.path(this.root.querySelector('#' + id)) + (this.shadow.getElementById(id) ? 's' : ''));
    \\    return [this.root.innerHTML, this.shadow.innerHTML, this.template.innerHTML, 'records', ...records, 'slots', ...slots, 'ranges', ...ranges, 'iterators', ...iterators, 'ids', ...ids,
    \\      'items', this.items.length, 'connected', this.elements().filter((e) => e.isConnected).length, 'log', ...this.log.splice(0)].join('\n');
    \\  }
    \\  point() { const nodes = []; const walk = document.createTreeWalker(this.pick([this.root, this.root, this.shadow])); while (walk.nextNode()) nodes.push(walk.currentNode);
    \\    const node = this.pick(nodes); return [node, this.next() % ((node.nodeType === 3 ? node.data.length : node.childNodes.length) + 1)]; }
    \\  // New live ranges and iterators at random places of the tree as it is.
    \\  mark() {
    \\    this.ranges = [0, 1, 2, 3].map(() => { const r = new Range(); const a = this.point(), b = this.point(); r.setStart(...a); r.setEnd(...b); return r; });
    \\    this.iterators = [0, 1, 2].map(() => { const i = document.createNodeIterator(this.pick([this.root, this.shadow])); for (let n = this.next() % 20; n > 0; n--) i.nextNode(); if (this.next() % 2) i.previousNode(); return i; });
    \\  }
    \\  attributes() {
    \\    let s = '';
    \\    const names = ['class', 'id', 'style', 'title', 'data-n', 'href', 'slot', 'hidden', 'nonce', 'lang'];
    \\    for (let n = this.next() % 4, from = this.next() % names.length; n > 0; n--) { const name = names[from++ % names.length];
    \\      s += ' ' + name + '="' + (name === 'id' ? 'i' + this.next() % 3 : name === 'style' ? 'color: red' : name === 'slot' ? this.pick(['s', '', 'other']) : name === 'href' ? this.pick(['/x', '#f', 'https://a.test/']) : 'v' + this.next() % 5) + '"'; }
    \\    return s;
    \\  }
    \\  text() { return this.pick(['x', ' ', 'a longer text than a word', '&amp; ', '&mdash;b', 'caf\u00e9', '\n']); }
    \\  markup(depth) {
    \\    let s = '';
    \\    for (let n = 1 + this.next() % 3; n > 0; n--) {
    \\      const kind = this.next() % 20;
    \\      if (kind < 7 || depth > 3) s += this.text();
    \\      else if (kind < 11) { const name = this.pick(['b', 'span', 'a', 'em', 'code']); s += '<' + name + this.attributes() + '>' + this.text() + '</' + name + '>'; }
    \\      else if (kind < 14) { const name = this.pick(['div', 'section', 'article', 'blockquote']); s += '<' + name + this.attributes() + '>' + this.markup(depth + 1) + '</' + name + '>'; }
    \\      else if (kind < 16) s += '<ul' + this.attributes() + '><li' + this.attributes() + '>' + this.markup(depth + 1) + '</li><li>' + this.text() + '</li></ul>';
    \\      else if (kind < 17) s += '<table><tr><td' + this.attributes() + '>' + this.text() + '</td></tr></table>';
    \\      else if (kind < 18) s += '<p' + this.attributes() + '>' + this.text() + '<br>' + this.text() + '</p>';
    \\      else s += this.pick(['<x-a title="t">c</x-a>', '<li is="x-li">built</li>', '<!--c-->', '<slot></slot>', '<p>open', '<img alt="i">', '<b><i>over</b>lap</i>']);
    \\    }
    \\    return s;
    \\  }
    \\  parts(name) { return name === 'TABLE' || name === 'TBODY' ? '<tr' + this.attributes() + '><td>' + this.text() + '</td></tr>' : name === 'TR' ? '<td>' + this.text() + '</td><th>h</th>' : name === 'UL' ? '<li' + this.attributes() + '>' + this.markup(2) + '</li><li>z' : name === 'DL' ? '<dt>' + this.text() + '</dt><dd>y</dd>' : null; }
    \\  call() {
    \\    current = this;
    \\    if (this.next() % 5 === 0) this.mark();
    \\    const target = this.pick([...this.elements(), this.host, this.host, this.shadow, this.template]);
    \\    const how = this.next() % 8, where = this.pick(['beforebegin', 'afterbegin', 'beforeend', 'afterend']);
    \\    const markup = ((this.next() % 2 && this.parts(target.nodeName)) || this.markup(0)) + (target === this.shadow ? '<p><slot name="s"></slot></p><slot></slot>' : '');
    \\    // The world's own nodes stay in it: their content changes, they do not go.
    \\    const own = [this.host, this.shadow, this.template], fixed = own.includes(target);
    \\    if (this.root.innerHTML.length > 4000) for (const c of [...this.root.children]) if (!own.includes(c)) c.innerHTML = '<div></div><ul></ul>';
    \\    try {
    \\      if (how < 4 || fixed) target.innerHTML = markup; else if (how < 7) target.insertAdjacentHTML(where, markup); else target.outerHTML = markup;
    \\    } catch (e) { this.log.push('threw ' + e.name); }
    \\    this.states.push([how, target.nodeName, where, markup].join(' ') + '\n' + this.state());
    \\    current = null;
    \\  }
    \\}
    \\globalThis.list = new World(); globalThis.each = new World();
    \\globalThis.differs = () => {
    \\  const a = list.states.splice(0), b = each.states.splice(0);
    \\  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) { const x = a[i].split('\n'), y = b[i].split('\n'); const at = x.findIndex((l, k) => l !== y[k]); return x[0] + '\nas a list: ' + x[at] + '\none by one: ' + y[at]; }
    \\  return a.length === b.length ? '' : 'calls ' + a.length + ' and ' + b.length;
    \\};
;

fn sameForWhatWatches(page: Page) !void {
    try run(page, worlds);
    var links: u64 = 0;
    for (0..40) |round| {
        links += try linksOf(page, "for (let i = 0; i < 10; i++) list.call();");
        {
            const agent = try Agent.begin(page, true);
            defer agent.end();
            try testing.expectEqual(@as(u64, 0), try linksOf(page, "for (let i = 0; i < 10; i++) each.call();"));
        }
        const difference = try text(page, "differs()");
        defer testing.allocator.free(difference);
        if (difference.len == 0) continue;
        std.log.err("round {d}: {s}", .{ round, difference });
        return error.TheListIsSeen;
    }
    // Most of the calls went the short way.
    try testing.expect(links > 800);
}

test "400 random sink calls: script sees of a list what it sees of its nodes one by one" {
    try native_read_page.onPage(sameForWhatWatches);
}

// ============================================================================
// Each of them by itself
// ============================================================================

fn customElements(page: Page) !void {
    try run(page,
        \\globalThis.log = [];
        \\customElements.define('x-a', class extends HTMLElement { constructor() { super(); log.push('made'); } connectedCallback() { log.push('in ' + this.parentNode.localName + ' after ' + (this.previousSibling && this.previousSibling.localName)); } });
        \\customElements.define('x-li', class extends HTMLLIElement { connectedCallback() { log.push('built-in'); } }, { extends: 'li' });
        \\globalThis.box = document.createElement('div'); document.body.append(box);
    );
    // A name a definition extends makes a plain element without `is`, as a list.
    try testing.expectEqual(@as(u64, 4), try linksOf(page, "box.innerHTML = '<ul><li>one</li><li>two</li></ul>';"));
    try expectText(page, "|true|true", "[log.splice(0), box.querySelector('li').constructor === HTMLLIElement, box.querySelector('li').matches(':defined')].join('|')");
    // A custom element, by its name or by `is`, is created, upgraded and connected by the steps; what
    // stands between them may still go in as lists.
    try run(page, "box.innerHTML = '<ul><li is=\"x-li\">one</li></ul><p>a</p><x-a></x-a>';");
    try expectText(page, "built-in,made,in div after p|true|true", "[log.splice(0), box.querySelector('li').constructor === customElements.get('x-li'), box.lastChild.constructor === customElements.get('x-a')].join('|')");
    // One in a tree the list goes into hears nothing of its new child, as DOM has it.
    try testing.expectEqual(@as(u64, 3), try linksOf(page, "box.lastChild.innerHTML = '<ul><li></li></ul><b></b>';"));
    try expectText(page, "", "String(log.splice(0))");
}

test "a list makes no custom element, and markup that has one leaves the short way" {
    try native_read_page.onPage(customElements);
}

fn scopedRegistry(page: Page) !void {
    try run(page,
        \\globalThis.registry = new CustomElementRegistry();
        \\globalThis.shadow = document.body.appendChild(document.createElement('div')).attachShadow({ mode: 'open', customElementRegistry: registry });
    );
    // An element of a scoped registry keeps it beside itself: each is created by itself.
    try testing.expectEqual(@as(u64, 0), try linksOf(page, "shadow.innerHTML = '<ul><li>one</li></ul>';"));
    try expectText(page, "true", "String(shadow.querySelector('li').customElementRegistry === registry)");
}

test "a list for a shadow root with a scoped registry is created element by element, with that registry" {
    try native_read_page.onPage(scopedRegistry);
}

fn mutationRecords(page: Page) !void {
    try run(page,
        \\globalThis.box = document.createElement('div'); document.body.append(box);
        \\box.innerHTML = '<p>old</p><i></i>';
        \\globalThis.heard = [];
        \\globalThis.observer = new MutationObserver((records) => heard.push(...records));
        \\observer.observe(document, { childList: true, subtree: true, characterData: true });
        \\globalThis.named = (n) => !n ? '-' : n.nodeName + (n.nodeType === 3 ? ':' + n.data : '');
        \\globalThis.records = () => [...heard.splice(0), ...observer.takeRecords()].map((r) => [named(r.target), '+' + [...r.addedNodes].map(named), '-' + [...r.removedNodes].map(named), named(r.previousSibling), named(r.nextSibling)].join(' ')).join('; ');
    );
    // One record a call, with the fragment's own children and nothing of what is below them.
    try testing.expect(0 < try linksOf(page, "box.innerHTML = '<ul><li>a</li><li>b</li></ul>';"));
    try expectText(page, "DIV +UL -P,I - -", "records()");
    try testing.expect(0 < try linksOf(page, "box.innerHTML = '<p>c<b>d</b></p>e';"));
    try expectText(page, "DIV +P,#text:e -UL - -", "records()");
    try testing.expect(0 < try linksOf(page, "box.firstChild.insertAdjacentHTML('afterend', '<em>f<b>g</b></em>');"));
    try expectText(page, "DIV +EM - P #text:e", "records()");
    try testing.expect(0 < try linksOf(page, "box.firstChild.outerHTML = '<ol><li>h</li></ol>';"));
    try expectText(page, "DIV +OL -P - EM", "records()");
    // Text that nobody could tell from new text could be: somebody watches, so it is new.
    try run(page, "box.innerHTML = 'one'; globalThis.first = box.firstChild; observer.takeRecords(); box.innerHTML = 'two';");
    try expectText(page, "DIV +#text:two -#text:one - -|false|one", "[records(), box.firstChild === first, first.data].join('|')");
}

test "a list's insertion is one mutation record, of the fragment's own children" {
    try native_read_page.onPage(mutationRecords);
}

fn slotChange(page: Page) !void {
    try run(page,
        \\globalThis.host = document.createElement('div'); document.body.append(host);
        \\globalThis.shadow = host.attachShadow({ mode: 'open' });
        \\shadow.innerHTML = '<p><slot name="s"></slot></p><slot></slot>';
        \\globalThis.log = [];
        \\shadow.addEventListener('slotchange', (e) => log.push(e.target.name || '-'));
        \\globalThis.nodes = () => [...shadow.querySelectorAll('slot')].map((s) => (s.name || '-') + '=' + s.assignedNodes().map((n) => n.localName || n.data)).join(' ') + ' heard ' + log.splice(0);
    );
    try testing.expectEqual(@as(u64, 2), try linksOf(page, "host.innerHTML = '<ul slot=s><li>a</li></ul>';"));
    try expectText(page, "s=ul -= heard s", "nodes()");
    try testing.expectEqual(@as(u64, 4), try linksOf(page, "host.innerHTML = '<b>x</b><i slot=s></i>y';"));
    try expectText(page, "s=i -=b,y heard s,-", "nodes()");
    // A slot's own content is what it shows while nothing is assigned to it.
    try run(page, "host.innerHTML = '';");
    try run(page, "log.length = 0; shadow.lastChild.innerHTML = '<b>c</b>d';");
    try expectText(page, "2 heard -", "shadow.lastChild.assignedNodes({ flatten: true }).length + ' heard ' + log.splice(0)");
}

test "a list's nodes are assigned to their slots, and each slot that changed says so once" {
    try native_read_page.onPage(slotChange);
}

fn liveRanges(page: Page) !void {
    try run(page,
        \\globalThis.box = document.createElement('div'); document.body.append(box);
        \\box.innerHTML = '<p>a</p><p>b</p><p>c</p>';
        \\globalThis.range = (start, end) => { const r = new Range(); r.setStart(box, start); r.setEnd(box, end); return r; };
        \\globalThis.around = range(1, 2); globalThis.end = range(3, 3); globalThis.inside = new Range(); inside.selectNodeContents(box.children[1].firstChild);
        \\globalThis.at = (r) => r.startContainer.nodeName + r.startOffset + '-' + r.endContainer.nodeName + r.endOffset;
    );
    // Insertion moves the offsets past it by the number of the list's own children: one, then two.
    try testing.expectEqual(@as(u64, 2), try linksOf(page, "box.firstChild.insertAdjacentHTML('beforebegin', '<ul><li>x</li></ul>');"));
    try expectText(page, "DIV2-DIV3 DIV4-DIV4 #text0-#text1", "[around, end, inside].map(at).join(' ')");
    try testing.expectEqual(@as(u64, 3), try linksOf(page, "box.firstChild.insertAdjacentHTML('afterend', '<b>y</b><i></i>');"));
    try expectText(page, "DIV4-DIV5 DIV6-DIV6 #text0-#text1", "[around, end, inside].map(at).join(' ')");
    // Replacing puts what was in the content at its parent's start.
    try testing.expectEqual(@as(u64, 1), try linksOf(page, "box.innerHTML = '<p>z</p>';"));
    try expectText(page, "DIV0-DIV0 DIV0-DIV0 DIV0-DIV0", "[around, end, inside].map(at).join(' ')");
}

test "a list's insertion moves the boundary points of live ranges as its children's do" {
    try native_read_page.onPage(liveRanges);
}

fn nodeIterators(page: Page) !void {
    try run(page,
        \\globalThis.box = document.createElement('div'); document.body.append(box);
        \\box.innerHTML = '<p>a</p><section><b>x</b><i>y</i></section><p>c</p>';
        \\globalThis.iterator = document.createNodeIterator(box, NodeFilter.SHOW_ELEMENT);
        \\while (iterator.nextNode().localName !== 'i');
        \\globalThis.at = () => iterator.referenceNode.localName + (iterator.pointerBeforeReferenceNode ? '<' : '>');
    );
    try expectText(page, "i>", "at()");
    // The reference was in what the list replaces: DOM's pre-remove steps move it before that.
    try testing.expectEqual(@as(u64, 2), try linksOf(page, "box.children[1].innerHTML = '<ul><li>one</li></ul>';"));
    try expectText(page, "section>", "at()");
    // And from there it meets the list's nodes.
    try expectText(page, "ul,li,p", "[iterator.nextNode(), iterator.nextNode(), iterator.nextNode()].map((n) => n.localName).join()");
}

test "a node iterator leaves what a list replaces and walks into the list" {
    try native_read_page.onPage(nodeIterators);
}

// ============================================================================
// Where the parser's current node is not in the document
// ============================================================================

fn parserNodeOutOfTheDocument(page: Page) !void {
    // Script takes the element the parser is in out of the document, and watches it: each node the
    // parser puts there is an insertion of its own.
    try run(page,
        \\globalThis.open = (watch) => {
        \\  const d = document.implementation.createHTMLDocument('');
        \\  d.open(); d.write('<div id="a">');
        \\  const a = d.getElementById('a'); a.remove();
        \\  const o = new MutationObserver(() => {});
        \\  if (watch) o.observe(a, { childList: true, subtree: true });
        \\  d.write('<ul><li>x</li></ul><p>y</p>');
        \\  return [o.takeRecords().map((r) => r.target.nodeName + '>' + r.addedNodes[0].nodeName).join(' '), a.innerHTML].join('|');
        \\};
    );
    try testing.expectEqual(@as(u64, 0), try linksOf(page, "globalThis.heard = open(true);"));
    try expectText(page, "DIV>UL UL>LI LI>#text DIV>P P>#text|<ul><li>x</li></ul><p>y</p>", "heard");
    // Watched by nobody, they go in as a list.
    try testing.expectEqual(@as(u64, 5), try linksOf(page, "globalThis.unheard = open(false);"));
    try expectText(page, "|<ul><li>x</li></ul><p>y</p>", "unheard");
}

test "nodes the parser puts in an element script took out and watches are heard one by one" {
    try native_read_page.onPage(parserNodeOutOfTheDocument);
}

fn parserNodeIsShadowHost(page: Page) !void {
    try expectText(page, "ul,p|<ul slot=\"\"><li>x</li></ul><p>y</p>",
        \\(() => {
        \\  const d = document.implementation.createHTMLDocument('');
        \\  d.open(); d.write('<div id="a">');
        \\  const a = d.getElementById('a'); a.remove();
        \\  const slot = a.attachShadow({ mode: 'open' }).appendChild(d.createElement('slot'));
        \\  d.write('<ul slot=""><li>x</li></ul><p>y</p>');
        \\  return slot.assignedNodes().map((n) => n.localName) + '|' + a.innerHTML;
        \\})()
    );
}

test "nodes the parser puts in a shadow host outside the document are assigned to its slot" {
    try native_read_page.onPage(parserNodeIsShadowHost);
}

fn parserHidesNonces(page: Page) !void {
    // Under a policy the response's header delivered a nonce is hidden once its element is inserted
    // (HTML 2.5.6), and the parser inserts one element of a list while it makes the next ones.
    const container = dom.policy_containers.of(page.document) orelse return error.NoPolicyContainer;
    container.csp_list.contains_header_policy = true;
    const links = try linksOf(page,
        \\document.open();
        \\document.write('<body><p nonce="abc">1</p><p>2</p><p nonce="abc">3</p><div><b nonce="abc">4</b></div>');
        \\document.close();
    );
    try testing.expect(links != 0);
    try expectText(page, "|abc |abc |abc", "[...document.querySelectorAll('[nonce]')].map((e) => e.getAttribute('nonce') + '|' + e.nonce).join(' ')");
    // The value was let go of as often as it was taken: others pass through the table, and it is
    // whole for the next element that has it.
    try expectText(page, "abc",
        \\(() => {
        \\  const e = document.createElement('i'), pass = () => { for (let i = 0; i < 300; i++) e.lang = 'passing ' + i; };
        \\  pass(); e.title = 'abc'; pass();
        \\  return e.title;
        \\})()
    );
}

test "a nonce hidden while the parser makes the rest of its list is let go of as often as it was taken" {
    try native_read_page.onPage(parserHidesNonces);
}

/// The change step of the lang attribute while the test runs: a full collection.
const Collecting = struct {
    var agent: ?*engine.Agent = null;
    var collections: usize = 0;

    fn step(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
        engine.requestGarbageCollection(agent orelse return);
        collections += 1;
    }
};

fn collectedInTheMiddle(page: Page) !void {
    const override = dom.attribute_change_steps.overrideForTest();
    defer override.restore();
    dom.attribute_change_steps.installForAttribute("http://www.w3.org/1999/xhtml", "lang", .{ .change = &Collecting.step });
    Collecting.agent = (page.browser.getRealm() orelse return error.NoRealm).agent;
    Collecting.collections = 0;
    defer Collecting.agent = null;
    // Strings and Trusted Type objects made for the call alone, of every length the binding reads in
    // its own way; markup the list takes, and markup the full parser does (a comment). What follows
    // the first element is read after the collection.
    try run(page,
        \\globalThis.markup = (n, end) => '<p lang="en">first ' + 'x'.repeat(n) + '</p><p title="t' + n + '">second ' + 'y'.repeat(n) + '</p>' + end + 'last ' + n;
        \\const policy = trustedTypes.createPolicy('p', { createHTML: (s) => s });
        \\globalThis.sinks = {
        \\  inner: (e, value) => { e.innerHTML = value(); return e.innerHTML; },
        \\  outer: (e, value) => { const box = e.parentNode; e.outerHTML = value(); return box.innerHTML; },
        \\  adjacent: (e, value) => { e.insertAdjacentHTML('beforeend', value()); return e.innerHTML; },
        \\  shadow: (e, value) => { const root = e.attachShadow({ mode: 'open' }); root.innerHTML = value(); return root.innerHTML; },
        \\};
        \\globalThis.wrong = () => {
        \\  const bad = [];
        \\  for (const how in sinks) for (const n of [0, 90, 5000]) for (const end of ['', '<!--c-->', '\\u65e5\\u672c']) for (const object of [false, true]) {
        \\    const e = document.createElement('div').appendChild(document.createElement('div'));
        \\    const got = sinks[how](e, () => object ? policy.createHTML(markup(n, end)) : markup(n, end));
        \\    if (got !== markup(n, end)) bad.push([how, n, end, object, got.slice(0, 80)].join(' '));
        \\  }
        \\  return bad.join('\\n');
        \\};
    );
    try expectText(page, "", "wrong()");
    try testing.expectEqual(@as(usize, 4 * 3 * 3 * 2), Collecting.collections);
}

test "a collection in the middle of a sink's parse takes nothing of the markup only the call holds" {
    try native_read_page.onPage(collectedInTheMiddle);
}

fn listsOnUsedPage(page: Page) !void {
    try run(page,
        \\// Each sink, onto a node in the document and onto one outside it.
        \\globalThis.sinks = () => {
        \\  const inside = document.body.appendChild(document.createElement('div')), outside = document.createElement('div');
        \\  for (const e of [inside, outside]) {
        \\    e.innerHTML = '<ul><li class="a" id="i">one</li><li>two <b>three</b></li></ul>';
        \\    e.insertAdjacentHTML('beforeend', '<p title="t">four</p>');
        \\    e.lastChild.outerHTML = '<p>five</p><p nonce="n" style="color: red">six</p>';
        \\    e.querySelector('ul').innerHTML = '<li>seven</li>';
        \\  }
        \\  inside.remove();
        \\};
        \\// The parser's own, into a document.
        \\globalThis.written = () => {
        \\  const d = document.implementation.createHTMLDocument('');
        \\  d.open(); d.write('<ul><li>eight</li></ul><p>nine</p>'); d.close();
        \\};
        \\globalThis.use = () => {
        \\  const add = (name) => document.body.appendChild(document.createElement(name));
        \\  add('style').textContent = 'p { color: red } li:first-child { color: blue } :focus { opacity: 0.5 }';
        \\  add('input').focus();
        \\  const dialog = add('dialog'); dialog.showModal(); dialog.close();
        \\  document.body.insertAdjacentHTML('beforeend', '<svg><g id="g"><path/></g><use href="#g"/></svg>');
        \\  getComputedStyle(document.body).color;
        \\  const box = add('div'); box.append('text', document.createElement('i'));
        \\  globalThis.kept = [new MutationObserver(() => {}), new Range(), document.createNodeIterator(document.body)];
        \\  kept[0].observe(document, { childList: true, subtree: true, attributes: true, characterData: true });
        \\  kept[1].setStart(box.firstChild, 1); kept[1].setEnd(box, 2);
        \\  kept[2].nextNode();
        \\  customElements.define('u-sed', class extends HTMLElement { connectedCallback() {} }); add('u-sed');
        \\  box.attachShadow({ mode: 'open' }).append(document.createElement('slot'));
        \\  const form = add('form'); form.innerHTML = '<input name="n">'; form.n;
        \\};
    );
    const sinks = try linksOf(page, "sinks()");
    const written = try linksOf(page, "written()");
    try testing.expect(sinks > 20 and written >= 2);
    try run(page, "use()");
    const container = dom.policy_containers.of(page.document) orelse return error.NoPolicyContainer;
    container.csp_list.contains_header_policy = true;
    try testing.expectEqual(sinks, try linksOf(page, "sinks()"));
    try testing.expectEqual(written, try linksOf(page, "written()"));
    // A client with a DOM agent hears of a sink's list once, where it goes in; of the parser's own
    // nodes one by one, as they come into the document.
    const agent = try Agent.begin(page, false);
    defer agent.end();
    try testing.expectEqual(sinks, try linksOf(page, "sinks()"));
    try testing.expectEqual(@as(u64, 0), try linksOf(page, "written()"));
}

test "a page somebody works in, with a DOM agent open, links as many of a sink's nodes as lists as a new one" {
    try native_read_page.onPage(listsOnUsedPage);
}

//! A component that script dropped - a shadow host, what is in it, and its shadow tree - goes as any small tree does
//! (GitHub #653, #758; dom.plain_teardown Slice.freeShadowRoot, freeTree): where the last of its wrappers' references goes,
//! its nodes' storage for the page's next one.
//!
//! A host and its shadow root each took their whole destruction chain, so the tree they are in waited in the agent's queue
//! for the event loop's idle time, however small, and none of its nodes left its storage. What this file pins:
//! - it engages, for a host at the root and one deeper, for one host in another, and for any order the wrappers die in;
//! - a shadow root that holds something its chain ends, and a host from which more hangs, take their chains;
//! - a component script has a node of stands;
//! - a component made in a dead one's storage is a new one: its shadow root knows no ID, slot, sheet or option of the dead.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const engine = h.engine;
const give_up = @import("give_up");
const prepared_elements = dom.prepared_elements;

fn scopeOf(page: h.Page) !*runtime.BrowserScope {
    return runtime.BrowserScope.ofInstance((try page.node("document")).instance());
}

fn queueOf(page: h.Page) *runtime.gc.DeferredTeardown {
    return engine.deferredTeardownOf(page.browser.getAgent().?).?;
}

/// What script dropped is found dead, and what the queue has is freed.
fn settle(page: h.Page) !void {
    try page.run("TestUtils.gc(); TestUtils.gc();");
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (queueOf(page).isEmpty()) return;
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
}

const page_start =
    \\globalThis.pattern = document.createElement('template');
    \\pattern.innerHTML = '<header id="top"><slot name="title"></slot></header><main><slot></slot></main>';
    \\globalThis.place = document.body.appendChild(document.createElement('section'));
    \\globalThis.sheet = new CSSStyleSheet();
    \\globalThis.make = (name = 'div', options = {}) => {
    \\  const host = document.createElement(name);
    \\  host.attachShadow({ mode: 'open', ...options }).append(pattern.content.cloneNode(true));
    \\  const title = document.createElement('h2'); title.slot = 'title'; title.textContent = 'Title';
    \\  host.append(title, document.createElement('p'));
    \\  return host;
    \\};
    \\customElements.define('x-made', class extends HTMLElement { constructor() { super(); this.attachShadow({ mode: 'open' }).innerHTML = '<b>x</b>'; } });
;

/// The nodes of `make()`: the host, its shadow root, four elements in it, and an h2 with a Text and a p.
const of_a_component = 9;

const Dropped = struct {
    what: []const u8,
    make: []const u8,
    /// The nodes of one, its shadow roots among them.
    nodes: u64,
    /// Whether it goes at once, and else by the queue.
    at_once: bool = true,
};

const dropped = [_]Dropped{
    .{ .what = "a component, put nowhere", .make = "make();", .nodes = of_a_component },
    .{ .what = "one with nothing in it and nothing in its shadow tree", .make = "document.createElement('div').attachShadow({ mode: 'open' });", .nodes = 2 },
    .{ .what = "one whose shadow root is closed, which script has last", .make = "const s = document.createElement('span').attachShadow({ mode: 'closed' }); s.append('text');", .nodes = 3 },
    .{ .what = "one put in the page and taken out", .make = "const n = make(); n.id = 'c' + i; place.append(n); n.remove();", .nodes = of_a_component },
    .{ .what = "one deep in a tree", .make = "const p = document.createElement('p'); p.append('before', make(), 'after'); p.normalize();", .nodes = of_a_component + 3 },
    .{ .what = "one in another's shadow tree, and one among its children", .make = "const n = make(); n.shadowRoot.append(make()); n.append(make('article'));", .nodes = 3 * of_a_component },
    .{ .what = "one whose nodes were looked at from the inside", .make = "let at = make().shadowRoot.querySelector('slot'); while (at) at = at.parentNode ?? at.host;", .nodes = of_a_component },
    .{ .what = "one whose assignment is manual, and assigned", .make = "const n = make('div', { slotAssignment: 'manual' }); n.shadowRoot.querySelector('slot').assign(n.firstChild);", .nodes = of_a_component, .at_once = false },
    // Something for the shadow root's own chain to end.
    .{ .what = "one whose shadow root adopted a style sheet", .make = "make().shadowRoot.adoptedStyleSheets = [sheet];", .nodes = of_a_component, .at_once = false },
    .{ .what = "one whose shadow root's style sheets were read", .make = "make().shadowRoot.styleSheets.length;", .nodes = of_a_component, .at_once = false },
    .{ .what = "one whose shadow root is listened to", .make = "make().shadowRoot.addEventListener('click', () => {});", .nodes = of_a_component, .at_once = false },
    // Something for the host's.
    .{ .what = "one whose host is listened to", .make = "make().addEventListener('click', () => {});", .nodes = of_a_component, .at_once = false },
    .{ .what = "a custom element", .make = "document.createElement('x-made');", .nodes = 4, .at_once = false },
    // A node in the shadow tree that takes its chain.
    .{ .what = "one with a listener in its shadow tree", .make = "make().shadowRoot.firstChild.addEventListener('click', () => {});", .nodes = of_a_component, .at_once = false },
};

fn whatGoesAtOnce() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    const scope = try scopeOf(page);
    var failed = false;
    for (dropped) |case| {
        const script = try std.fmt.allocPrint(testing.allocator, "(function () {{ for (let i = 0; i < 100; i++) {{ {s} }} }})();", .{case.make});
        defer testing.allocator.free(script);
        // The first round makes what stays: a name's record, the style engine's.
        try page.run(script);
        try settle(page);
        const live = dom.instance_bridge.entryCount(scope);
        const held = scope.dom_memory.held();
        const before = queueOf(page).books;
        try page.run(script);
        try settle(page);
        const after = queueOf(page).books;
        const alone = after.freed_lone - before.freed_lone;
        const queued = after.queued - before.queued;
        const right = dom.instance_bridge.entryCount(scope) == live and scope.dom_memory.held() == held and
            (if (case.at_once) alone == 100 and queued == 0 and after.freed_nodes - before.freed_nodes == 100 * case.nodes else alone == 0 and queued == 100);
        if (!right) std.debug.print("{s}: {d} freed at once and {d} queued, {d} nodes freed for {d}, {d} live for {d}, {d} bytes for {d}\n", .{ case.what, alone, queued, after.freed_nodes - before.freed_nodes, 100 * case.nodes, dom.instance_bridge.entryCount(scope), live, scope.dom_memory.held(), held });
        failed = !right or failed;
    }
    try testing.expect(!failed);
}

test "a component that script dropped goes with the last of its wrappers, unless more hangs from its host or its shadow root" {
    try h.onFreshThread(whatGoesAtOnce);
}

fn asksForFew() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    const scope = try scopeOf(page);
    const components = 2000;
    const source = "(function () { for (let i = 0; i < 2000; i++) { const n = make(); place.append(n); n.remove(); } })();";
    try page.run(source);
    try page.run("TestUtils.gc(); TestUtils.gc();");
    for (0..2) |_| {
        errdefer std.debug.print("{d} rest\n", .{prepared_elements.resting(scope)});
        try testing.expect(prepared_elements.resting(scope) >= components * of_a_component * 8 / 10);
        const before = scope.slab.stats().total_allocated;
        try page.run(source);
        const asked = scope.slab.stats().total_allocated - before;
        errdefer std.debug.print("asked for {d}\n", .{asked});
        // The fragment of each clone is one more. Of each interface the newest five hundred or so wait.
        try testing.expect(asked <= 10 * 700);
        try page.run("TestUtils.gc(); TestUtils.gc();");
    }
}

test "past the first collection a page that makes and drops components asks the heap for few of their nodes" {
    try h.onFreshThread(asksForFew);
}

fn scriptHasOne() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    // Of each component one node, and each of them another: the host, the shadow root, a slot, the title's text.
    try page.run(
        \\globalThis.kept = [];
        \\(function () {
        \\  for (let i = 0; i < 80; i++) { const n = make(); n.id = 'k' + i; kept.push([n, n.shadowRoot, n.shadowRoot.querySelector('slot'), n.firstChild.firstChild][i % 4]); }
        \\})();
    );
    try settle(page);
    // What was freed would be another node by now.
    try page.run("(function () { for (let i = 0; i < 400; i++) make().id = 'other'; })();");
    try page.run(
        \\kept.forEach((n, i) => {
        \\  const root = n.getRootNode({ composed: true }), shadow = root.shadowRoot, slots = [...shadow.querySelectorAll('slot')];
        \\  const right = root.id === 'k' + i && shadow.host === root && shadow.getElementById('top') === shadow.firstChild && root.firstChild.assignedSlot === slots[0]
        \\    && slots[1].assignedNodes()[0] === root.lastChild && shadow.innerHTML === pattern.innerHTML && root.textContent === 'Title';
        \\  if (!right) throw new Error('component ' + i + ': ' + root.outerHTML + ' ' + shadow.innerHTML);
        \\});
    );
}

test "a component of which script has one node stands, whichever it is" {
    try h.onFreshThread(scriptHasOne);
}

fn isANewOne() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    const scope = try scopeOf(page);
    // What dies was anything but a new component: its options, its IDs, its slots, a tree of other nodes.
    try page.run(
        \\globalThis.use = () => {
        \\  for (let i = 0; i < 3000; i++) {
        \\    const n = make(i % 2 ? 'div' : 'section', { mode: i % 3 ? 'open' : 'closed', delegatesFocus: i % 5 === 0, slotAssignment: i % 7 ? 'named' : 'manual', clonable: i % 2 === 0, serializable: i % 4 === 0 });
        \\    n.className = 'dead'; n.id = 'dead' + i;
        \\    if (n.shadowRoot) { n.shadowRoot.firstChild.id = 'dead'; n.shadowRoot.append(document.createElement('slot'), 'dead'); if (i % 9 === 0) n.shadowRoot.replaceChildren(); }
        \\    if (i % 4 === 0) { place.append(n); n.remove(); }
        \\  }
        \\};
        \\use();
    );
    try page.run("TestUtils.gc(); TestUtils.gc(); use();");
    try page.run("TestUtils.gc(); TestUtils.gc();");
    try testing.expect(prepared_elements.resting(scope) >= 9000);
    const before = scope.slab.stats().total_allocated;
    try page.run(
        \\(function () {
        \\  const wrong = [], all = [];
        \\  for (let i = 0; i < 2000; i++) {
        \\    const n = document.createElement(i % 2 ? 'div' : 'section'), s = n.attachShadow({ mode: 'open' });
        \\    if (n.attributes.length || n.parentNode || n.isConnected || n.firstChild || n.shadowRoot !== s) wrong.push(i + ' host');
        \\    if (s.host !== n || s.mode !== 'open' || s.delegatesFocus || s.slotAssignment !== 'named' || s.clonable || s.serializable) wrong.push(i + ' options');
        \\    if (s.firstChild || s.getElementById('dead') || s.getElementById('top') || s.querySelector('slot') || s.ownerDocument !== document) wrong.push(i + ' tree');
        \\    if (s.adoptedStyleSheets.length || s.styleSheets.length || s.customElementRegistry !== customElements || s.activeElement) wrong.push(i + ' own');
        \\    const p = n.appendChild(document.createElement('p'));
        \\    if (p.assignedSlot !== null) wrong.push(i + ' assigned to a dead slot');
        \\    s.append(pattern.content.cloneNode(true));
        \\    if (p.assignedSlot !== s.lastChild.firstChild || s.getElementById('top') !== s.firstChild) wrong.push(i + ' filled');
        \\    all.push(n);
        \\  }
        \\  if (new Set(all.map((n) => n.shadowRoot)).size !== 2000) wrong.push('two of them are one');
        \\  if (wrong.length) throw new Error(wrong.slice(0, 5).join('; '));
        \\})();
    );
    // It engaged: seven nodes of each, of which most were written into dead ones.
    try testing.expect(scope.slab.stats().total_allocated - before < 2000 * 4);
}

test "a component made where a dead one was is a new one" {
    try h.onFreshThread(isANewOne);
}

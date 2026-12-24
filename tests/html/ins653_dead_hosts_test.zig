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

/// The nodes of `make()`: the host, its shadow root, four elements in it, and an h2 with a Text and a p; and the fragment that
/// the four came in, a tree of its own.
const of_a_component = 10;

const Dropped = struct {
    what: []const u8,
    make: []const u8,
    /// The nodes of one, its shadow roots among them and the fragments.
    nodes: u64,
    /// How many `make()` it has: as many fragments go by themselves.
    fragments: u64 = 1,
    /// Whether it goes at once, and else by the queue.
    at_once: bool = true,
};

const dropped = [_]Dropped{
    .{ .what = "a component, put nowhere", .make = "make();", .nodes = of_a_component },
    .{ .what = "one with nothing in it and nothing in its shadow tree", .make = "document.createElement('div').attachShadow({ mode: 'open' });", .nodes = 2, .fragments = 0 },
    .{ .what = "one whose shadow root is closed, which script has last", .make = "const s = document.createElement('span').attachShadow({ mode: 'closed' }); s.append('text');", .nodes = 3, .fragments = 0 },
    .{ .what = "one put in the page and taken out", .make = "const n = make(); n.id = 'c' + i; place.append(n); n.remove();", .nodes = of_a_component },
    .{ .what = "one deep in a tree", .make = "const p = document.createElement('p'); p.append('before', make(), 'after'); p.normalize();", .nodes = of_a_component + 3 },
    .{ .what = "one in another's shadow tree, and one among its children", .make = "const n = make(); n.shadowRoot.append(make()); n.append(make('article'));", .nodes = 3 * of_a_component, .fragments = 3 },
    .{ .what = "one whose nodes were looked at from the inside", .make = "let at = make().shadowRoot.querySelector('slot'); while (at) at = at.parentNode ?? at.host;", .nodes = of_a_component },
    .{ .what = "one whose assignment is manual, and assigned", .make = "const n = make('div', { slotAssignment: 'manual' }); n.shadowRoot.querySelector('slot').assign(n.firstChild);", .nodes = of_a_component, .at_once = false },
    // Something for the shadow root's own chain to end.
    .{ .what = "one whose shadow root adopted a style sheet", .make = "make().shadowRoot.adoptedStyleSheets = [sheet];", .nodes = of_a_component, .at_once = false },
    .{ .what = "one whose shadow root's style sheets were read", .make = "make().shadowRoot.styleSheets.length;", .nodes = of_a_component, .at_once = false },
    .{ .what = "one whose shadow root is listened to", .make = "make().shadowRoot.addEventListener('click', () => {});", .nodes = of_a_component },
    // Something for the host's.
    .{ .what = "one whose host is listened to", .make = "make().addEventListener('click', () => {});", .nodes = of_a_component, .at_once = false },
    .{ .what = "a custom element", .make = "document.createElement('x-made');", .nodes = 4, .fragments = 0, .at_once = false },
    // A node in the shadow tree that takes its chain, and one whose listeners go with it.
    .{ .what = "one with a nonce in its shadow tree", .make = "make().shadowRoot.firstChild.nonce = 'n';", .nodes = of_a_component, .at_once = false },
    .{ .what = "one with a listener in its shadow tree", .make = "make().shadowRoot.firstChild.addEventListener('click', () => {});", .nodes = of_a_component },
};

/// How often a round makes each. The copies of a pattern's element share its list of attributes, as many as 255 of them, and with more a
/// second list is made that the pattern keeps in place of the first (dom.element_data AttributeList.max_holders): three a time a hundred times
/// came past it where the collector let them stand, and left the figure a list off.
const times = 60;

fn whatGoesAtOnce() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    const scope = try scopeOf(page);
    var failed = false;
    for (dropped) |case| {
        const script = try std.fmt.allocPrint(testing.allocator, "(function () {{ for (let i = 0; i < {d}; i++) {{ {s} }} }})();", .{ times, case.make });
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
        const alone = (after.freed_lone - before.freed_lone) -| times * case.fragments;
        const queued = after.queued - before.queued;
        const right = dom.instance_bridge.entryCount(scope) == live and scope.dom_memory.held() == held and
            (if (case.at_once) alone == times and queued == 0 and after.freed_nodes - before.freed_nodes == times * case.nodes else alone == 0 and queued == times);
        if (!right) std.debug.print("{s}: {d} freed at once and {d} queued, {d} nodes freed for {d}, {d} live for {d}, {d} bytes for {d}\n", .{ case.what, alone, queued, after.freed_nodes - before.freed_nodes, times * case.nodes, dom.instance_bridge.entryCount(scope), live, scope.dom_memory.held(), held });
        failed = !right or failed;
    }
    try testing.expect(!failed);
}

test "a component that script dropped goes with the last of its wrappers, unless more hangs from its host or its shadow root" {
    try h.onFreshThread(whatGoesAtOnce);
}

/// How many nodes `source` asked the heap for; null when a collection of its own accord came while it ran, which ends the period
/// in the middle: what was not taken by then goes back, and the newest of both parts are too young (runtime.DeadStorage.openFor).
fn askedBy(page: h.Page, scope: *runtime.BrowserScope, source: []const u8) !?usize {
    const opened = prepared_elements.opened(scope);
    const before = scope.slab.stats().total_allocated;
    try page.run(source);
    return if (prepared_elements.opened(scope) == opened) scope.slab.stats().total_allocated - before else null;
}

fn asksForFew() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    const scope = try scopeOf(page);
    const components = 1500;
    const source = "(function () { for (let i = 0; i < 1500; i++) { const n = make(); place.append(n); n.remove(); } })();";
    var after_a_whole_one = false;
    var looked: usize = 0;
    for (0..8) |_| {
        const asked = try askedBy(page, scope, source);
        try page.run("TestUtils.gc();");
        if (asked != null) try rests(scope, components * of_a_component * 9 / 10);
        if (after_a_whole_one) if (asked) |count| {
            // Of each of the nine interfaces the newest thousand or so wait, or fewer (runtime.DeadStorage.leastAge).
            try askedAtMost(9 * 1040, count);
            looked += 1;
        };
        after_a_whole_one = asked != null;
    }
    errdefer std.debug.print("{d} of 8 rounds ran without a collection, after one that did\n", .{looked});
    try testing.expect(looked >= 2);
}

fn rests(scope: *runtime.BrowserScope, at_least: usize) !void {
    const resting = prepared_elements.resting(scope);
    if (resting >= at_least) return;
    std.debug.print("{d} rest, not {d}\n", .{ resting, at_least });
    return error.TooFewRest;
}

fn askedAtMost(most: usize, asked: usize) !void {
    if (asked <= most) return;
    std.debug.print("asked for {d}, not at most {d}\n", .{ asked, most });
    return error.AskedForTooMany;
}

test "past the first collection a page that makes and drops components asks the heap for few of their nodes" {
    try h.onFreshThread(asksForFew);
}

/// Declarative ones, of which no script had a node: none has a wrapper to be freed with, so they go by the queue.
fn noScriptHadThem() !void {
    const page = try h.Page.open();
    defer page.close();
    const queue = queueOf(page);
    const round = "place.setHTMLUnsafe(text); place.textContent = '';";
    try page.run(
        \\globalThis.place = document.body.appendChild(document.createElement('section'));
        \\globalThis.text = '<div><template shadowrootmode="open"><header><slot></slot></header></template><p>x</p></div>'.repeat(700);
    );
    try page.run(round);
    try settle(page);
    const before = queue.books;
    try page.run(round);
    for (0..8) |_| try page.run("document.normalize();");
    // A host, its shadow root and the two in it, a p and its Text. The last 64 KiB of small dead trees wait (small_floor).
    const freed = queue.books.freed_nodes - before.freed_nodes;
    const plain = queue.books.freed_plain - before.freed_plain;
    errdefer std.debug.print("{d} nodes freed at a return to script, {d} of them the plain way, for {d}\n", .{ freed, plain, 700 * 6 });
    try testing.expect(freed >= 700 * 6 * 8 / 10);
    try testing.expectEqual(freed, plain);
}

test "components that no script had go the plain way too, and at a return to script as other small trees" {
    try h.onFreshThread(noScriptHadThem);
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

/// Of a shadow root the wrapper alone died: its host stands, held by script, by what it is in, or by the page. It is held by
/// nothing else then, and one that is empty reads as a node of its own that nobody has.
fn staysWithItsHost() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run(
        \\globalThis.held = [];
        \\(function () {
        \\  for (let i = 0; i < 600; i++) {
        \\    const n = document.createElement(i % 2 ? 'div' : 'section'), s = n.attachShadow({ mode: 'open', clonable: true, delegatesFocus: i % 5 === 0 });
        \\    n.setAttribute('i', i);
        \\    // Nothing was in it, something was, something is.
        \\    if (i % 4 > 1) s.append('text', document.createElement('slot'));
        \\    if (i % 4 === 2) s.replaceChildren();
        \\    if (i % 3 === 0) held.push(n); else if (i % 3 === 1) place.append(n); else { const p = document.createElement('p'); p.append(n); held.push(p); }
        \\  }
        \\})();
    );
    // A collection of the young ones takes a wrapper that nothing but its node names; a full one goes from the host to it.
    for (0..3) |_| try page.run("(function () { for (let i = 0; i < 300000; i++) globalThis.garbage = [i]; })();");
    try settle(page);
    // They died; and what was freed would be another's by now.
    var died: usize = 0;
    var at = (try page.node("place")).firstChild();
    while (at) |host| : (at = host.next_sibling) died += @intFromBool(dom.tree_helpers.shadowRootForHost(host).?.wrapper.isEmpty());
    errdefer std.debug.print("{d} of the 200 wrappers died\n", .{died});
    try testing.expect(died >= 150);
    // Its host takes it to another document and back, where nothing looks for a wrapper it has not.
    try page.run("document.implementation.createHTMLDocument('').body.append(place); document.body.append(place);");
    try page.run("(function () { for (let i = 0; i < 2000; i++) document.createElement('span').attachShadow({ mode: 'closed' }); })();");
    try page.run(
        \\(function () {
        \\  const wrong = [], hosts = [...held.map((n) => n.localName === 'p' ? n.firstChild : n), ...place.children];
        \\  if (hosts.length !== 600) wrong.push(hosts.length + ' hosts');
        \\  for (const n of hosts) {
        \\    const i = +n.getAttribute('i'), s = n.shadowRoot, many = i % 4 === 3 ? 2 : 0;
        \\    if (!s || s.host !== n || s.mode !== 'open' || s.delegatesFocus !== (i % 5 === 0) || s.childNodes.length !== many || s.isConnected !== n.isConnected) wrong.push(i + ' lost its shadow root');
        \\    else if (n.cloneNode(true).shadowRoot?.childNodes.length !== many) wrong.push(i + ' its clone');
        \\  }
        \\  if (wrong.length) throw new Error(wrong.length + ' of 600: ' + wrong.slice(0, 5).join('; '));
        \\})();
    );
    try dom.refcount.verifyTree(try page.node("document"));
}

test "a shadow root whose wrapper alone died stays with its host, an empty one too" {
    try h.onFreshThread(staysWithItsHost);
}

fn isANewOne() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    const scope = try scopeOf(page);
    // What dies was anything but a new component: its options, its IDs, its slots, a tree of other nodes.
    try page.run(
        \\globalThis.use = () => {
        \\  for (let i = 0; i < 1500; i++) {
        \\    const n = make(i % 2 ? 'div' : 'section', { mode: i % 3 ? 'open' : 'closed', delegatesFocus: i % 5 === 0, slotAssignment: i % 7 ? 'named' : 'manual', clonable: i % 2 === 0, serializable: i % 4 === 0 });
        \\    n.className = 'dead'; n.id = 'dead' + i;
        \\    if (n.shadowRoot) { n.shadowRoot.firstChild.id = 'dead'; n.shadowRoot.append(document.createElement('slot'), 'dead'); if (i % 9 === 0) n.shadowRoot.replaceChildren(); }
        \\    if (i % 4 === 0) { place.append(n); n.remove(); }
        \\  }
        \\};
    );
    // Engaged once in a round that no collection of its own accord came into, and right in every one.
    for (0..8) |_| {
        const whole = try askedBy(page, scope, "use();") != null;
        try page.run("TestUtils.gc();");
        const asked = try askedBy(page, scope, a_new_one) orelse continue;
        if (!whole) continue;
        // Each has eight nodes.
        try askedAtMost(1200 * 8 / 2, asked);
        return;
    }
    return error.EachRoundHadACollection;
}

const a_new_one =
    \\(function () {
    \\  const wrong = [], all = [];
    \\  for (let i = 0; i < 1200; i++) {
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
    \\  if (new Set(all.map((n) => n.shadowRoot)).size !== 1200) wrong.push('two of them are one');
    \\  if (wrong.length) throw new Error(wrong.slice(0, 5).join('; '));
    \\})();
;

test "a component made where a dead one was is a new one" {
    try h.onFreshThread(isANewOne);
}

/// A shadow root is born with its host's document and is its host's at once: what the steps of "attach a shadow root" leave.
fn isAttached() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run(
        \\(function () {
        \\  const wrong = [], inert = document.implementation.createHTMLDocument('');
        \\  for (let i = 0; i < 300; i++) for (const d of [document, inert]) {
        \\    const n = d.createElement('div'), s = n.attachShadow({ mode: 'open', delegatesFocus: true, slotAssignment: 'manual', clonable: true, serializable: true });
        \\    if (s.ownerDocument !== d || s.host !== n || n.shadowRoot !== s || s.isConnected || s.parentNode || s.getRootNode() !== s || s.getRootNode({ composed: true }) !== n) wrong.push('new');
        \\    if (!s.delegatesFocus || s.slotAssignment !== 'manual' || !s.clonable || !s.serializable || s.mode !== 'open') wrong.push('options');
        \\    if (s.customElementRegistry !== (d === document ? customElements : null)) wrong.push('registry');
        \\    s.innerHTML = '<p id="p">x</p>';
        \\    place.append(n);
        \\    if (s.ownerDocument !== document || s.firstChild.ownerDocument !== document || !s.isConnected || !s.firstChild.isConnected || s.getElementById('p') !== s.firstChild) wrong.push('adopted and connected');
        \\    n.remove();
        \\    if (s.isConnected || s.firstChild.isConnected || s.host !== n) wrong.push('removed');
        \\  }
        \\  const n = place.appendChild(document.createElement('div')), s = n.attachShadow({ mode: 'closed' });
        \\  if (!s.isConnected || n.shadowRoot || s.host !== n) wrong.push('of a connected host');
        \\  for (const [name, throws] of [['span', false], ['x-plain', false], ['x-made', true], ['a', true], ['font-face', true], ['ul', true]]) {
        \\    let threw = false;
        \\    try { document.createElement(name).attachShadow({ mode: 'open' }); } catch (e) { threw = e.name === 'NotSupportedError'; }
        \\    if (threw !== throws) wrong.push('name ' + name);
        \\  }
        \\  if (wrong.length) throw new Error([...new Set(wrong)].join('; '));
        \\})();
    );
    try dom.refcount.verifyTree(try page.node("document"));
    try settle(page);
    try dom.refcount.verifyTree(try page.node("document"));
}

test "a shadow root that is born with its host's document is attached as the steps attach one" {
    try h.onFreshThread(isAttached);
}

//! What script can see is never what a collection changes (lane ins653; GitHub #653, #758, #921).
//!
//! A component that a page drops goes in one of several ways: whole, with the last of its wrappers, or node by node through
//! its destruction chains, at once or by the agent's queue; and its nodes' storage is written into again. Which way it is
//! depends on what hangs from it, and on which of its wrappers a collection finds dead first. The other files of this lane
//! give each case by itself. This one gives them together: a walk of a few hundred random steps over components, some of them
//! custom elements, that are made, moved between their light and shadow trees, two documents and each other, cloned, renamed,
//! assigned, listened to, observed and dropped. It is taken twice from the same seed, in one page with collections at random
//! steps and in the other with none of its own accord, and each step says what it sees of a random node that script kept, for
//! every other seed with the color that the styles of the trees around it give it, each round the whole of every tree that one
//! is in. Both have to say the same. In a Debug build each node that is freed the plain way takes its chain beside it, which has
//! to find nothing left (dom.plain_teardown), and what is freed is poison.
//!
//! At the end script lets everything go, and as many nodes live as did before the walk.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const engine = h.engine;
const give_up = @import("give_up");

const rounds = 16;
const steps = 60;

const page_start =
    \\globalThis.inert = document.implementation.createHTMLDocument('');
    \\globalThis.place = document.body.appendChild(document.createElement('section')), globalThis.slots = document.getElementsByTagName('slot');
    \\globalThis.pattern = document.createElement('template');
    \\pattern.innerHTML = '<header id="top"><slot name="title">none</slot></header><main><slot></slot></main>';
    \\globalThis.sheet = new CSSStyleSheet();
    \\globalThis.kept = [], globalThis.ranges = [], globalThis.observers = [], globalThis.tell = () => {};
    \\customElements.define('x-part', class extends HTMLElement {
    \\  constructor() { super(); this.attachShadow({ mode: 'open' }).innerHTML = '<b>part</b><slot></slot>'; }
    \\  connectedCallback() { tell('in', this); }
    \\  disconnectedCallback() { tell('out', this); }
    \\  adoptedCallback() { tell('adopted', this); }
    \\});
    \\globalThis.begin = (seed, collects) => {
    \\  let state = seed, made = 0, heard = [], lines = [];
    \\  const draw = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 16) % n; };
    \\  const any = (list) => list[draw(list.length)], node = () => any(kept);
    \\  const keep = (n) => { if (kept.length < 24) kept.push(n); else kept[draw(24)] = n; };
    \\  const size = (n) => n.querySelectorAll ? n.querySelectorAll('*').length : 0;
    \\
    \\  // What script sees of a node, by the names its walk gave: no identity, which the two pages do not share.
    \\  const name = (n) => !n ? '-' : n.nodeType === 1 ? n.localName + (n.getAttribute('n') ?? '') + (n.id && '#' + n.id) + (n.slot && '/' + n.slot)
    \\    : n.nodeType === 3 ? "'" + n.data + "'" : n.nodeType === 11 ? (n.host ? 'shadow of ' + name(n.host) : 'fragment') : n.nodeName;
    \\  const look = (n) => {
    \\    const root = n.getRootNode(), saw = [name(n), n.parentNode ? name(n.parentNode) + ':' + [...n.parentNode.childNodes].indexOf(n) : 'alone', name(root), name(n.getRootNode({ composed: true })), n.isConnected, n.childNodes.length, n.ownerDocument === inert];
    \\    if (n.assignedSlot !== undefined) saw.push('in ' + name(n.assignedSlot));
    \\    if (n.localName === 'slot') saw.push(n.assignedNodes().map(name).join('+'), n.assignedNodes({ flatten: true }).map(name).join('+'));
    \\    if (n.shadowRoot) saw.push(n.shadowRoot.host === n, n.shadowRoot.childNodes.length, n.shadowRoot.adoptedStyleSheets.length);
    \\    if (root.getElementById) saw.push(name(root.getElementById('top')), name(root.getElementById('id3')));
    \\    if (seed % 2 && n.nodeType === 1) saw.push(getComputedStyle(n).color);
    \\    return saw.join(' ');
    \\  };
    \\  const text = (n) => n.nodeType === 3 ? name(n) : '<' + name(n) + (n.shadowRoot ? '{' + [...n.shadowRoot.childNodes].map(text).join('') + '}' : '') + [...n.childNodes].map(text).join('') + '>';
    \\  const top = (n) => { const root = n.getRootNode({ composed: true }); return root.nodeType === 9 ? place : root; };
    \\
    \\  const element = () => { const n = document.createElement(any(['div', 'section', 'p', 'span', 'article', 'x-part'])); if (draw(2)) n.setAttribute('n', made++); return n; };
    \\  const fill = [
    \\    (to) => to.append(pattern.content.cloneNode(true)),
    \\    (to) => { to.innerHTML = '<p>a<slot></slot></p><slot name=title></slot><slot name=title><b>fallback</b></slot>'; },
    \\    (to) => { const s = document.createElement('slot'); if (draw(2)) s.name = 'title'; to.append(s, 'text' + made++); },
    \\    (to) => { const inner = host(); to.append(element(), inner); if (draw(2)) inner.append(document.createElement('slot')); },
    \\    (to) => { to.innerHTML = '<style>:host { color: rgb(1, 1, 1) } ::slotted(*) { color: rgb(2, 2, 2) } slot { color: rgb(3, 3, 3) } h2 { color: rgb(4, 4, 4) }</style><slot name=title></slot><slot></slot>'; },
    \\    () => {},
    \\  ];
    \\  const host = () => {
    \\    const n = element(), s = n.shadowRoot ?? n.attachShadow({ mode: draw(6) ? 'open' : 'closed', clonable: draw(2) === 1, slotAssignment: draw(5) ? 'named' : 'manual', delegatesFocus: draw(4) === 0 });
    \\    any(fill)(s);
    \\    if (draw(2)) { const title = document.createElement('h2'); title.slot = 'title'; title.textContent = 'Title ' + made++; n.append(title); }
    \\    if (draw(2)) n.append(element(), 'text' + made++);
    \\    if (draw(12) === 0) s.adoptedStyleSheets = [sheet];
    \\    if (draw(4) === 0) keep(s);
    \\    return n;
    \\  };
    \\  const go = () => {
    \\    const at = draw(kept.length), n = kept[at];
    \\    const to = any([n.parentNode, n.firstChild, n.lastChild, n.nextSibling, n.previousSibling, n.host, n.shadowRoot, n.assignedSlot, n.assignedNodes?.()[0], n.getRootNode(), n.getRootNode({ composed: true })]);
    \\    if (to && !to.contains(place)) kept[at] = to;
    \\  };
    \\  globalThis.tell = (what, n) => heard.push(what + ' ' + name(n));
    \\  const hear = (e) => heard.push(e.type + ' ' + name(e.target)), told = (records) => heard.push(...records.map((r) => r.type + ' ' + name(r.target) + ' ' + r.addedNodes.length + ' ' + r.removedNodes.length));
    \\  const does = [
    \\    () => keep(host()), () => keep(host()), () => keep(host()), go, go, go, go,
    \\    () => { node().append(node()); }, () => { const n = node(); n.insertBefore(node(), n.firstChild); }, () => { node().replaceWith(node(), 'text' + made++); },
    \\    () => { node().remove(); }, () => { node().replaceChildren(); }, () => { node().textContent = draw(2) ? 'text' + made++ : ''; },
    \\    () => { node().id = any(['top', 'id3', '']); }, () => { node().slot = any(['title', '', 'other']); }, () => { node().name = any(['title', '', 'other']); },
    \\    () => { const n = node(); if (size(n) < 60) keep(n.cloneNode(true)); }, () => { const n = node(); if (size(n) < 60) keep(document.importNode(n, true)); },
    \\    () => { kept.splice(draw(kept.length), 1); }, () => { kept.splice(draw(kept.length), 2); }, () => { kept.splice(draw(kept.length), 4); },
    \\    () => { any([inert, document]).adoptNode(node()); }, () => { place.append(node()); }, () => { place.prepend(node(), 'text' + made++); }, () => { place.replaceChildren(); },
    \\    () => { const slots = kept.filter((n) => n.localName === 'slot'); if (slots.length) any(slots).assign(...[node(), node()].filter((n) => n.nodeType !== 11)); },
    \\    () => { node().addEventListener('slotchange', hear); }, () => { node().innerHTML = '<i>x</i><slot id=id3></slot>'; }, () => { node().normalize(); },
    \\    () => { node().innerHTML = '<x-part>light</x-part>'; }, () => { node().setHTMLUnsafe('<div><template shadowrootmode=open shadowrootclonable><slot></slot></template><p>in</p></div>'); },
    \\    () => { node().moveBefore(node(), null); }, () => { const n = node(); place.moveBefore(n, place.firstChild); },
    \\    () => { const range = document.createRange(); range.selectNodeContents(node()); ranges[draw(3)] = range; }, () => { ranges.pop(); },
    \\    () => { const observer = new MutationObserver(told); observer.observe(node(), { childList: true, subtree: true, attributes: true }); observers.push(observer); if (observers.length > 2) observers.shift().disconnect(); },
    \\  ];
    \\  globalThis.round = (count) => {
    \\    // What the microtasks of the last one told.
    \\    lines = heard.splice(0);
    \\    for (let i = 0; i < count; i++) {
    \\      while (kept.length < 4) keep(host());
    \\      const what = draw(does.length);
    \\      let threw = '';
    \\      try { does[what](); } catch (e) { threw = e.name; }
    \\      if (draw(20) === 0 && collects) TestUtils.gc();
    \\      if (kept.length) lines.push(what + ' ' + threw + ' ' + look(node()));
    \\    }
    \\    lines.push(...ranges.map((r) => name(r.startContainer) + ' ' + r.startOffset + ' ' + name(r.endContainer) + ' ' + r.endOffset));
    \\    lines.push(...new Set(kept.map(top).map(text)), slots.length + ' slots');
    \\    return lines.join('\n');
    \\  };
    \\};
    \\globalThis.end = () => { kept.length = 0; ranges.length = 0; for (const observer of observers.splice(0)) observer.disconnect(); place.replaceChildren(); globalThis.said = null; };
;

fn scopeOf(page: h.Page) !*runtime.BrowserScope {
    return runtime.BrowserScope.ofInstance((try page.node("document")).instance());
}

fn queueOf(page: h.Page) *runtime.gc.DeferredTeardown {
    return engine.deferredTeardownOf(page.browser.getAgent().?).?;
}

/// Everything goes that nothing holds.
fn settle(page: h.Page) !void {
    const deadline = give_up.Deadline.default();
    for (0..3) |_| {
        try page.run("TestUtils.gc(); TestUtils.gc();");
        while (true) {
            _ = try page.browser.runEventLoopBlocking(20);
            if (queueOf(page).isEmpty()) break;
            if (deadline.expired()) return error.TestConditionNeverCame;
        }
    }
}

fn begin(page: h.Page, seed: u32, collects: bool) !void {
    var buffer: [64]u8 = undefined;
    try page.run(try std.fmt.bufPrint(&buffer, "begin({d}, {});", .{ seed, collects }));
}

/// What a round said, and with the end of its script its microtasks run. The caller's to free.
fn roundOf(page: h.Page) ![]u8 {
    try page.run(std.fmt.comptimePrint("globalThis.said = round({d});", .{steps}));
    return engine.evaluateClassicScriptToString(page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 = "said" }, "", null, testing.allocator, .{ .report = ignore });
}

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn expectSame(seed: u32, round: usize, expected: []const u8, actual: []const u8) !void {
    if (std.mem.eql(u8, expected, actual)) return;
    var at: usize = 0;
    while (at < expected.len and at < actual.len and expected[at] == actual[at]) at += 1;
    const from = std.mem.lastIndexOfScalar(u8, expected[0..at], '\n') orelse 0;
    std.debug.print("seed {d}, round {d}: without a collection\n{s}\nand with some\n{s}\n", .{ seed, round, expected[from..@min(expected.len, at + 200)], actual[from..@min(actual.len, at + 200)] });
    return error.ACollectionIsSeen;
}

fn walkTwice(seed: u32) !void {
    var said: [rounds][]u8 = undefined;
    var kept: usize = 0;
    defer for (said[0..kept]) |one| testing.allocator.free(one);
    {
        const page = try h.Page.open();
        defer page.close();
        try page.run(page_start);
        try begin(page, seed, false);
        for (&said) |*one| {
            one.* = try roundOf(page);
            kept += 1;
        }
    }
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    // Another walk first: what a page keeps for good is made, and this one begins in storage that was anything.
    try begin(page, seed +% 7, true);
    for (0..2) |_| testing.allocator.free(try roundOf(page));
    try page.run("end();");
    try settle(page);
    const scope = try scopeOf(page);
    const live = dom.instance_bridge.entryCount(scope);
    const before = queueOf(page).books;
    try begin(page, seed, true);
    for (said, 0..) |expected, round| {
        const now = try roundOf(page);
        defer testing.allocator.free(now);
        try expectSame(seed, round, expected, now);
        // The queue's trees go between two tasks after some rounds, and at a return to script after the others.
        if (round % 3 == 0) _ = try page.browser.runEventLoopBlocking(1);
    }
    try dom.refcount.verifyTree(try page.node("document"));
    try page.run("end();");
    try settle(page);
    const after = queueOf(page).books;
    errdefer std.debug.print("seed {d}: {d} live for {d}; {d} trees went with their last wrapper and {d} by the queue, {d} of {d} nodes the plain way\n", .{
        seed,                         dom.instance_bridge.entryCount(scope),  live,                                   after.freed_lone - before.freed_lone,
        after.queued - before.queued, after.freed_plain - before.freed_plain, after.freed_nodes - before.freed_nodes,
    });
    try testing.expectEqual(live, dom.instance_bridge.entryCount(scope));
    // Each way was taken.
    try testing.expect(after.freed_lone - before.freed_lone >= 20 and after.queued - before.queued >= 20 and after.freed_plain - before.freed_plain >= 200);
    try testing.expect(after.freed_nodes - before.freed_nodes > after.freed_plain - before.freed_plain);
}

fn walks() !void {
    for ([_]u32{ 1, 653, 758, 921 }) |seed| try walkTwice(seed);
}

test "a page that makes, moves, clones and drops components at random sees nothing of what a collection frees" {
    try h.onFreshThread(walks);
}

//! Lane evt657 round 23 (GitHub #947): an element that a page listens to and drops before it is put anywhere goes with the
//! next young collection.
//!
//! A node's wrapper may go in a young collection once script has let go of it, and a lone node goes with its wrapper. Not one
//! that a page listens to, or observes: the collector's walk of a tree goes by its wrappers, and has to find the listeners of a
//! node in it (dom.wrapper_tracing.stay). So every element that was listened to lived till the next full collection: it was
//! copied twice, and old when it died; of the 9,200 instructions of an element made, listened to and dropped a third was that.
//! The walk begins at a tree's root, wrapped or not, so a root's wrapper may go: that is every element not put anywhere yet. Once
//! it has a parent, or a host, its wrapper stays as it did.
//!
//! The first test counts the nodes that one young collection lets go of, and those with listeners that are left. The second
//! gets nodes that are listened to into trees and among a tree's holders, each way there is, lets go of them, and hears each
//! after collections of both kinds.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const h = @import("refcount_holders_helpers.zig");
const Probes = @import("natural_collection.zig").Probes;

const Fixture = struct {
    page: h.Page,
    probes: Probes = .{},
    live: engine.BuiltinFunction = undefined,
    let_go: engine.BuiltinFunction = undefined,

    /// `self` stays where it is: the realm borrows its functions.
    fn open(self: *Fixture) !void {
        self.* = .{ .page = try h.Page.open() };
        errdefer self.page.close();
        const realm = self.page.browser.getRealm() orelse return error.NoRealm;
        try self.probes.define(realm);
        self.live = .{ .steps = liveNodes, .data = self };
        try engine.defineBuiltinFunction(realm, "liveNodes", 0, &self.live);
        self.let_go = .{ .steps = letGo, .data = self };
        try engine.defineBuiltinFunction(realm, "letGo", 0, &self.let_go);
        try self.page.run(helpers);
    }

    fn liveNodes(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Fixture = @ptrCast(@alignCast(data.?));
        return runtime.JSValue.fromNumber(@floatFromInt(h.dom.instance_bridge.entryCount(self.page.browser.scope)));
    }

    /// The trees that nothing holds any more: freed at once, or queued for the event loop to free.
    fn letGo(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Fixture = @ptrCast(@alignCast(data.?));
        const books = self.page.browser.agent_host.deferred_teardown.books;
        return runtime.JSValue.fromNumber(@floatFromInt(books.freed_lone + books.queued));
    }

    /// `source`'s answer, which says "ok" or what is wrong.
    fn expectOk(self: *Fixture, source: []const u8) !void {
        const said = try engine.evaluateClassicScriptToString(self.page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignore });
        defer testing.allocator.free(said);
        try testing.expectEqualStrings("ok", said);
    }
};

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

const helpers =
    \\// A young collection of the engine's own: arrays that nobody keeps, until one has run.
    \\globalThis.collectYoung = () => { const at = minorCollections(); let last; while (minorCollections() === at) last = new Array(1 << 14).fill(0); return last.length; };
    \\// A member that returns to script, where what a collection found is let go of.
    \\globalThis.returns = 0;
    \\globalThis.return_ = () => { document.body.title = 'x' + ++returns; };
    \\globalThis.f = () => {};
    \\globalThis.listened = {
    \\  'a function': (e) => { e.addEventListener('click', f); },
    \\  'a function and options': (e) => { e.addEventListener('click', f, { passive: true }); },
    \\  'an object': (e) => { e.addEventListener('click', { handleEvent: f }); },
    \\  'a handler': (e) => { e.onclick = f; },
    \\  'an observer': (e) => { new MutationObserver(f).observe(e, { attributes: true }); },
    \\};
    \\// Made in a frame of its own, so that no register of the caller's holds one.
    \\globalThis.make = (how, n) => { const listen = listened[how]; for (let i = 0; i < n; i++) listen(document.createElement('div')); };
    \\for (const how in listened) make(how, 3);
;

fn goesYoung() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.page.close();
    try f.expectOk(
        \\(() => {
        \\  const wrong = [];
        \\  for (const how in listened) {
        \\    collectYoung(); return_();
        \\    const before = letGo(), live = liveNodes();
        \\    make(how, 2000); collectYoung(); return_();
        \\    const went = letGo() - before, left = liveNodes() - live;
        \\    if (went < 1900) wrong.push(`${how}: ${went} of 2000 went`);
        \\    // One that is observed has more to end than its listeners, and waits for the event loop's idle time.
        \\    if (left > 100 && how !== 'an observer') wrong.push(`${how}: ${left} of 2000 left`);
        \\  }
        \\  return wrong.join('; ') || 'ok';
        \\})()
    );
}

test "evt657 r23: an element that is listened to and put nowhere goes with a young collection" {
    try h.onFreshThread(goesYoung);
}

/// Ways to a node that is listened to and that script has let go of: `make` makes one, listened to by `hear`, and `reach` finds
/// the `i`th again.
const ways =
    \\globalThis.root = document.body.appendChild(document.createElement('main'));
    \\globalThis.kept = []; globalThis.heard = 0;
    \\globalThis.el = (name = 'b') => document.createElement(name);
    \\globalThis.hear = (e) => { e.addEventListener('x', () => { heard++; }); return e; };
    \\const below = (i) => root.children[i];
    \\globalThis.ways = {
    \\  'listened to, then put in the page': [() => { root.append(hear(el())); }, below],
    \\  'put in the page, then listened to': [() => { hear(root.appendChild(el())); }, below],
    \\  'by insertBefore': [() => { const first = root.firstChild ?? root.appendChild(el('i')); root.insertBefore(hear(el()), root.lastChild); }, below],
    \\  'in a fragment': [() => { const some = document.createDocumentFragment(); some.append(hear(el())); root.append(some); }, below],
    \\  'by replaceChildren, below another': [() => { const p = el('p'); p.replaceChildren(hear(el())); root.append(p); }, (i) => below(i).firstChild],
    \\  'by replaceWith': [() => { const at = root.appendChild(el('i')); at.replaceWith(hear(el())); }, below],
    \\  'made by the parser': [() => { const p = el('p'); p.innerHTML = '<b></b>'; hear(p.firstChild); root.append(p); }, (i) => below(i).firstChild],
    \\  'taken out and put back': [() => { const e = hear(root.appendChild(el())); e.remove(); root.append(e); }, below],
    \\  'below one that is listened to as well': [() => { const p = hear(el('p')); p.append(hear(el())); root.append(p); }, (i) => below(i).firstChild],
    \\  'in a tree of its own that script has the root of': [() => { const p = el('p'); p.append(hear(el())); kept.push(p); }, (i) => kept[i].firstChild],
    \\  'the root of a tree that script has a child of': [() => { const p = hear(el('p')); kept.push(p.appendChild(el('i'))); }, (i) => kept[i].parentNode],
    \\  'a fragment that script has a child of': [() => { const some = hear(document.createDocumentFragment()); kept.push(some.appendChild(el('i'))); }, (i) => kept[i].parentNode],
    \\  'in a shadow tree': [() => { const host = el('div'); host.attachShadow({ mode: 'open' }).append(hear(el())); root.append(host); }, (i) => below(i).shadowRoot.firstChild],
    \\  'a shadow root': [() => { const host = el('div'); hear(host.attachShadow({ mode: 'open' })); root.append(host); }, (i) => below(i).shadowRoot],
    \\  'in a template': [() => { const t = el('template'); t.content.append(hear(el())); root.append(t); }, (i) => below(i).content.firstChild],
    \\  "a template's contents": [() => { const t = el('template'); hear(t.content); root.append(t); }, (i) => below(i).content],
    \\  'where a range begins': [() => { const range = document.createRange(); range.setStart(hear(el()), 0); kept.push(range); }, (i) => kept[i].startContainer],
    \\  "an event's target": [() => { const event = new Event('y'); hear(el()).dispatchEvent(event); kept.push(event); }, (i) => kept[i].target],
    \\  "a walker's root": [() => { kept.push(document.createTreeWalker(hear(el()))); }, (i) => kept[i].root],
    \\  'a document that script has a node of': [() => { const d = document.implementation.createHTMLDocument(''); hear(d); kept.push(d.body); }, (i) => kept[i].ownerDocument],
    \\  'in another document': [() => { const e = hear(el()); const d = document.implementation.createHTMLDocument(''); d.body.append(e); kept.push(d); }, (i) => kept[i].body.firstChild],
    \\  'a text': [() => { root.append(hear(document.createTextNode('t'))); root.append(el('i')); }, (i) => below(i).previousSibling],
    \\};
    \\globalThis.exercise = (n) => {
    \\  const wrong = [];
    \\  for (const way in ways) {
    \\    const [make, reach] = ways[way];
    \\    (() => { for (let i = 0; i < n; i++) make(); })();
    \\    for (let k = 0; k < 2; k++) { collectYoung(); return_(); }
    \\    TestUtils.gc(); TestUtils.gc();
    \\    for (let k = 0; k < 2; k++) { collectYoung(); return_(); }
    \\    heard = 0;
    \\    (() => { for (let i = 0; i < n; i++) reach(i).dispatchEvent(new Event('x')); })();
    \\    if (heard !== n) wrong.push(`${way}: ${heard} of ${n}`);
    \\    root.replaceChildren(); kept.length = 0;
    \\  }
    \\  return wrong.join('; ') || 'ok';
    \\};
;

fn heardWherever() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.page.close();
    try f.page.run(ways);
    try f.expectOk("exercise(20)");
}

test "evt657 r23: a node that is listened to is heard wherever it is, whatever collections ran since script let go of it" {
    try h.onFreshThread(heardWherever);
}

/// A node of one tree goes to another, over and over: what is said of its wrapper is said once.
fn movesAbout() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.page.close();
    try f.page.run(ways);
    try f.expectOk(
        \\(() => {
        \\  const a = root.appendChild(el('p')), b = root.appendChild(el('p'));
        \\  (() => { for (let i = 0; i < 50; i++) a.append(hear(el())); })();
        \\  for (let round = 0; round < 6; round++) {
        \\    (() => { const [from, to] = round % 2 ? [b, a] : [a, b]; while (from.firstChild) to.append(from.firstChild); })();
        \\    collectYoung(); return_();
        \\    if (round % 3 === 2) TestUtils.gc();
        \\  }
        \\  heard = 0;
        \\  for (const e of a.children) e.dispatchEvent(new Event('x'));
        \\  return a.children.length === 50 && heard === 50 ? 'ok' : `${heard} of ${a.children.length}`;
        \\})()
    );
}

test "evt657 r23: nodes that are listened to and move from tree to tree are heard at the end" {
    try h.onFreshThread(movesAbout);
}

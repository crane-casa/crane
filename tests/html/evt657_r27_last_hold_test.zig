//! Lane evt657 round 27 (GitHub #947): an element that a dead event was the last to have goes as one that only its wrapper had,
//! and an event that a callback made and dropped ends as one of the page's own script does.
//!
//! An event keeps its target (DOM 2.2) with a counted reference of its own. A collection finds the two dead together, and the
//! safe point after it lets go of every wrapper's reference in one go, but ends only as many events as it has time for: the
//! rest are the last to have their elements. Each such element was weighed, queued, looked for and freed by itself, by the
//! queue of dead trees, and its storage went to the heap. What a dead object's plain end gives up last goes now with the
//! others of its run, as a dead wrapper's does (gc.DeferredTeardown.takeLastHold, dom.refcount_teardown.releaseDead).
//!
//! Inside a callback, where most of a page's script runs, a dead event was looked at, taken off its list and ended by itself,
//! and gave the heap its two blocks: those that the callback made end in runs too (v8_wrapper.cpp `endPlainRun`), and leave
//! their storage to its next ones.
//!
//! The first test counts the trees that are queued when events go that were the last to have an element, a text or a small
//! tree, in the page's script and in a callback. The second counts what the heap is asked for by a callback that makes events.
//! The third has events be the last to have nodes of every kind, some of which something else needs.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const h = @import("refcount_holders_helpers.zig");
const give_up = @import("give_up");
const Probes = @import("natural_collection.zig").Probes;

const Fixture = struct {
    page: h.Page,
    probes: Probes = .{},
    builtins: [functions.len]engine.BuiltinFunction = undefined,

    const functions = .{
        .{ "liveNodes", liveNodes },
        .{ "queuedTrees", queuedTrees },
        .{ "askedOfTheHeap", askedOfTheHeap },
    };

    /// `self` stays where it is: the realm borrows its functions.
    fn open(self: *Fixture) !void {
        self.* = .{ .page = try h.Page.open() };
        errdefer self.page.close();
        const realm = self.page.browser.getRealm() orelse return error.NoRealm;
        try self.probes.define(realm);
        inline for (functions, 0..) |function, i| {
            self.builtins[i] = .{ .steps = function[1], .data = self };
            try engine.defineBuiltinFunction(realm, function[0], 0, &self.builtins[i]);
        }
        try self.page.run(helpers);
    }

    fn liveNodes(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Fixture = @ptrCast(@alignCast(data.?));
        return runtime.JSValue.fromNumber(@floatFromInt(h.dom.instance_bridge.entryCount(self.page.browser.scope)));
    }

    fn queuedTrees(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Fixture = @ptrCast(@alignCast(data.?));
        return runtime.JSValue.fromNumber(@floatFromInt(self.page.browser.agent_host.deferred_teardown.books.queued));
    }

    fn askedOfTheHeap(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Fixture = @ptrCast(@alignCast(data.?));
        return runtime.JSValue.fromNumber(@floatFromInt(self.page.browser.scope.slab.stats().total_allocated));
    }

    /// The string `source` answers, which says "ok" or what is wrong.
    fn expectOk(self: *Fixture, source: []const u8) !void {
        const said = try engine.evaluateClassicScriptToString(self.page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = say });
        defer testing.allocator.free(said);
        try testing.expectEqualStrings("ok", said);
    }

    /// `expectOk` of a function's answer, which a timer's callback asks for.
    fn expectOkInACallback(self: *Fixture, comptime function: []const u8) !void {
        try self.page.run("globalThis.said = ''; setTimeout(() => { try { said = " ++ function ++ "; } catch (why) { said = String(why); } }, 0);");
        const waiting: give_up.Deadline = .default();
        while (!try self.hasSaid()) {
            if (!waiting.on("the callback's answer")) return error.NoAnswer;
            _ = try self.page.browser.runEventLoopBlocking(20);
        }
        try self.expectOk("said");
    }

    fn hasSaid(self: *Fixture) !bool {
        const said = try engine.evaluateClassicScriptToString(self.page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 = "said" }, "", null, testing.allocator, .{ .report = say });
        defer testing.allocator.free(said);
        return said.len != 0;
    }
};

fn say(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("{s}\n", .{info.message});
}

const helpers =
    \\// A young collection of the engine's own: arrays that nobody keeps, until one has run.
    \\globalThis.collectYoung = () => { const at = minorCollections(); let last; while (minorCollections() === at) last = new Array(1 << 14).fill(0); return last.length; };
    \\// Members that return to script, where what a collection found is let go of, a slice at a time.
    \\globalThis.returns = 0;
    \\globalThis.return_ = () => { for (let i = 0; i < 400; i++) document.body.title = 'x' + ++returns; };
    \\globalThis.f = () => {};
    \\globalThis.el = (name = 'b') => document.createElement(name);
    \\globalThis.kept = [];
    \\// Made in a frame of its own, so that no register of the caller's holds one: `n` nodes whose events are kept, and go last.
    \\globalThis.give = (make, n) => { for (let i = 0; i < n; i++) { const e = new Event('x'); make().dispatchEvent(e); kept.push(e); } };
;

const goes =
    \\globalThis.lone = {
    \\  'an element': () => el('div'),
    \\  'one that is listened to': () => { const e = el('div'); e.addEventListener('x', f); return e; },
    \\  'one with attributes': () => { const e = el('div'); e.id = 'x'; e.className = 'a b'; return e; },
    \\  'a text': () => document.createTextNode('t'),
    \\  'a tree': () => { const p = el('p'); p.append(el('i'), 't'); return p; },
    \\};
    \\globalThis.goesWithEvents = (collect) => {
    \\  const wrong = [];
    \\  for (const how in lone) {
    \\    give(lone[how], 50); kept.length = 0; collect(); return_();
    \\    give(lone[how], 2000); collectYoung(); return_();
    \\    const queued = queuedTrees(), live = liveNodes();
    \\    kept.length = 0; collect(); return_();
    \\    // A callback ends them a slice at a time, and waits between two.
    \\    for (let i = 0; i < 1000 && live - liveNodes() < 1900; i++) return_();
    \\    const waited = queuedTrees() - queued, went = live - liveNodes();
    \\    if (waited > 200) wrong.push(`${how}: ${waited} of 2000 queued`);
    \\    if (went < 1900) wrong.push(`${how}: ${went} of 2000 went`);
    \\  }
    \\  return wrong.join('; ') || 'ok';
    \\};
;

fn goWithTheirEvents() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.page.close();
    try f.page.run(goes);
    try f.expectOk("goesWithEvents(() => { TestUtils.gc(); })");
}

test "evt657 r27: a node that a dead event was the last to have is not queued" {
    try h.onFreshThread(goWithTheirEvents);
}

fn goWithTheirEventsInACallback() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.page.close();
    try f.page.run(goes);
    // What hangs from a node may be older than the callback: a tree waits for the queue there.
    try f.page.run("delete lone['a tree'];");
    try f.expectOkInACallback("goesWithEvents(collectYoung)");
}

test "evt657 r27: a node that a callback made, and a dead event was the last to have, is not queued inside it" {
    try h.onFreshThread(goWithTheirEventsInACallback);
}

/// What a page's callback asks the heap for once the first ones of a kind have died.
fn callbacksAskForFew() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.page.close();
    try f.page.run(
        \\globalThis.loud = document.body.appendChild(el()); loud.addEventListener('x', f);
        \\globalThis.quiet = document.body.appendChild(el());
        \\globalThis.kinds = {
        \\  'an event nothing is done with': () => { new Event('x'); },
        \\  'an event nobody hears': () => { quiet.dispatchEvent(new Event('x')); },
        \\  'an event that is heard': () => { loud.dispatchEvent(new Event('x', { bubbles: true })); },
        \\  'a custom event': () => { loud.dispatchEvent(new CustomEvent('x', { detail: 1 })); },
        \\};
        \\globalThis.asksForFew = () => {
        \\  const wrong = [];
        \\  for (const kind in kinds) {
        \\    const make = kinds[kind];
        \\    const round = () => { const before = askedOfTheHeap(); for (let i = 0; i < 5000; i++) make(); const asked = askedOfTheHeap() - before; collectYoung(); return_(); return asked; };
        \\    round(); round();
        \\    const asked = Math.max(round(), round(), round());
        \\    if (asked > 1500) wrong.push(`${kind}: ${asked} of 5000 asked of the heap`);
        \\  }
        \\  return wrong.join('; ') || 'ok';
        \\};
    );
    try f.expectOkInACallback("asksForFew()");
}

test "evt657 r27: a callback that makes and sends events asks the heap for few" {
    try h.onFreshThread(callbacksAskForFew);
}

/// Nodes of which an event is the last to have one, and some that something else still needs.
const ways =
    \\globalThis.root = document.body.appendChild(el('main'));
    \\globalThis.held = [];
    \\const ways = {
    \\  // What goes with the event.
    \\  'an element': [() => el()],
    \\  'a shadow host': [() => { const host = el('div'); host.attachShadow({ mode: 'open' }).append(el(), 't'); return host; }],
    \\  // Its event forgets it at the end of the dispatch.
    \\  'a shadow root': [() => { const host = el('div'); return host.attachShadow({ mode: 'open' }); }],
    \\  'a child of a tree nobody has': [() => { const p = el('p'); p.append(el(), el()); return p.lastChild; }],
    \\  'a fragment': [() => { const some = document.createDocumentFragment(); some.append(el()); return some; }],
    \\  "a template's contents": [() => { const t = el('template'); t.innerHTML = '<b>t</b>'; return t.content; }],
    \\  'an element with a rare block': [() => { const e = el(); e.dataset.x = 1; e.style.color = 'red'; e.classList.add('y'); return e; }],
    \\  'an element a second event has too': [() => { const e = el(), second = new Event('y'); e.dispatchEvent(second); kept.push(second); return e; }],
    \\  'a custom element': [() => el('x-r27')],
    \\  'a document': [() => document.implementation.createHTMLDocument('')],
    \\  // What something else has, and how to get to the last of them.
    \\  'an element in the page': [() => root.appendChild(el()), () => root.lastChild],
    \\  'a child of a tree script has': [() => { const p = el('p'); held.push(p); return p.appendChild(el()); }, () => held.at(-1).firstChild],
    \\  'a root script has a child of': [() => { const p = el('p'); held.push(p.appendChild(el())); return p; }, () => held.at(-1).parentNode],
    \\  'where a range begins': [() => { const e = el(), range = document.createRange(); range.setStart(e, 0); held.push(range); return e; }, () => held.at(-1).startContainer],
    \\};
    \\customElements.define('x-r27', class extends HTMLElement {});
    \\// `looks`: script gets each target again before the events go, which gives it a wrapper once more.
    \\globalThis.exercise = (n, collect, looks) => {
    \\  const wrong = [];
    \\  for (const way in ways) {
    \\    const [make, reach] = ways[way];
    \\    give(make, 3); kept.length = 0; collect(); return_();
    \\    const live = liveNodes();
    \\    give(make, n);
    \\    const made = liveNodes() - live;
    \\    collectYoung(); return_();
    \\    if (looks && !kept.every((e) => e.target === null || e.target.dispatchEvent(new Event('z')))) wrong.push(`${way}: a target went`);
    \\    kept.length = 0; collect(); collect(); return_();
    \\    const left = liveNodes() - live;
    \\    if (reach && left < made) wrong.push(`${way}: ${made - left} went that something has`);
    \\    if (reach && !reach().dispatchEvent(new Event('z'))) wrong.push(`${way}: not there`);
    \\    held.length = 0; root.replaceChildren();
    \\  }
    \\  return wrong.join('; ') || 'ok';
    \\};
;

fn everyWay() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.page.close();
    try f.page.run(ways);
    inline for (.{ "false", "true" }) |looks| {
        try f.expectOk("exercise(40, () => { TestUtils.gc(); }, " ++ looks ++ ")");
        try f.expectOkInACallback("exercise(40, collectYoung, " ++ looks ++ ")");
        try f.expectOk("exercise(40, collectYoung, " ++ looks ++ ")");
    }
    // Nothing of any round is left once the queue has run.
    const scope = f.page.browser.scope;
    var live: usize = 0;
    var bytes: usize = 0;
    for (0..4) |round| {
        try f.expectOkInACallback("exercise(10, collectYoung, false)");
        try f.expectOk("exercise(10, () => { TestUtils.gc(); }, true)");
        try f.page.run("TestUtils.gc(); TestUtils.gc();");
        while (!f.page.browser.agent_host.deferred_teardown.isEmpty()) _ = try f.page.browser.runEventLoopBlocking(20);
        if (round > 1) {
            try testing.expectEqual(live, h.dom.instance_bridge.entryCount(scope));
            try testing.expectEqual(bytes, scope.dom_memory.held());
        }
        live = h.dom.instance_bridge.entryCount(scope);
        bytes = scope.dom_memory.held();
    }
}

test "evt657 r27: whatever a dead event was the last to have goes, and nothing that something else has" {
    try h.onFreshThread(everyWay);
}

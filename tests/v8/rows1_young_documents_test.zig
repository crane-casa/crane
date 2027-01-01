//! GitHub #2423: a document that a page parses, reads and drops goes with the next young collection, with its whole tree.
//!
//! V8 lets a young collection take a wrapper only while it is as its interface's template made it, and a document's never is: `location` is
//! an own property of each. So a parsed document waited for a full collection, and what it held outside of V8's heap brought one after
//! another. What this file pins:
//! - a dropped document is gone behind a young collection, whether script read something of it or not. (One whose `implementation` a page
//!   read waits for a full one, for each of the two holds the other; so do one that `new Document()` made, and a copy.);
//! - what script put on one is there for as long as anything of the document's tree is;
//! - one that is kept is what it is behind any collection: its identity, its `location`, its named elements, its listeners.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;
const DeferredTeardown = runtime.gc.DeferredTeardown;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    std.debug.print("the adapter reports no counter named {s}\n", .{name});
    return error.CounterMissing;
}

/// One young collection, and no safe point after it.
fn young(page: *const Page) !void {
    const before = try counter("full_gc_count");
    ffi.v8_test_Isolate_MinorGC(isolateOf(page), 1);
    try testing.expectEqual(before, try counter("full_gc_count"));
}

fn full(page: *const Page) void {
    ffi.v8_test_Isolate_CollectWithoutDrain(isolateOf(page));
}

fn safePoint(page: *const Page) void {
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
}

const makers = [_][]const u8{
    "new DOMParser().parseFromString('<p>a<b>b</b></p>', 'text/html')",
    "new DOMParser().parseFromString('<a><b/></a>', 'text/xml')",
    "document.implementation.createHTMLDocument('t')",
    "document.implementation.createDocument(null, 'a')",
};

/// What a page does with one before it drops it.
const uses = [_][]const u8{
    "",
    "d.nodeType;",
    "d.documentElement && d.documentElement.childNodes.length;",
    "d.location;",
    "d.querySelectorAll('b').length;",
};

test "rows1: a document that a page makes, reads and drops is gone behind a young collection" {
    if (!v8.young_objects.enabled) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    var failed = false;
    for (makers) |make| for (uses) |use| {
        errdefer std.debug.print("{s} {s}\n", .{ make, use });
        var source: [512]u8 = undefined;
        const round = try std.fmt.bufPrint(&source, "for (let i = 0; i < 40; i++) {{ const d = {s}; {s} }} 'ok'", .{ make, use });
        // The first of an interface in a realm is made the long way.
        try ok(page.realm, round);
        full(&page);
        safePoint(&page);
        const before = try counter("node_wrappers");
        try ok(page.realm, round);
        try young(&page);
        try young(&page);
        safePoint(&page);
        const left = try counter("node_wrappers") - before;
        // The last few a loop made may be named by a register still.
        if (left > 6) {
            failed = true;
            std.debug.print("{d} wrappers of 40 dropped documents are left: {s}; {s}\n", .{ left, make, use });
        }
    };
    if (failed) return error.DocumentsAreLeft;
}

test "rows1: what a document is and has stays for as long as anything of its tree does, whichever collections take its wrapper" {
    if (!v8.young_objects.enabled) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm,
        \\globalThis.parsed = (text) => new DOMParser().parseFromString(text, 'text/html');
        \\globalThis.plain = '<p id=p>a</p>'; globalThis.named = '<form name=first></form><p id=p>a</p>';
        \\globalThis.heard = []; globalThis.keys = new WeakMap(); globalThis.kept = {}; globalThis.all = [];
        \\// The document itself is kept: as it was made, with something of the page's on it, and with an element that has a name.
        \\globalThis.make = () => {
        \\  kept.untouched = parsed(plain); kept.marked = parsed(plain); kept.marked.mark = 1; kept.named = parsed(named);
        \\  // Its body alone is, and script has put on the document what it must find there again.
        \\  { const d = parsed(plain); kept.body = d.body; }
        \\  { const d = parsed(plain); d.mark = 2; kept.markedBody = d.body; }
        \\  { const d = parsed(plain); keys.set(d, 3); kept.keyBody = d.body; }
        \\  { const d = parsed(plain); d.addEventListener('told', () => heard.push('told')); kept.heardBody = d.body; }
        \\  { const d = parsed(plain); Object.setPrototypeOf(d, Object.create(Document.prototype, { own: { value: 4 } })); kept.otherBody = d.body; }
        \\  // Names that come before the wrapper that asks for them, and after it.
        \\  { const d = parsed(named); kept.namedBody = d.body; }
        \\  { const d = parsed(plain); const f = d.createElement('form'); f.name = 'later'; d.body.append(f); kept.laterBody = d.body; }
        \\  // Nothing of it but an object that knows a place in it.
        \\  { const d = parsed(plain); d.mark = 5; kept.range = d.createRange(); kept.range.selectNodeContents(d.getElementById('p')); }
        \\  { const d = parsed(plain); d.mark = 6; kept.iterator = d.createNodeIterator(d); }
        \\  { const d = parsed(plain); d.mark = 7; kept.list = d.getElementsByTagName('p'); }
        \\  { const d = parsed(plain); d.mark = 8; kept.observer = new MutationObserver(() => {}); kept.observer.observe(d, { childList: true, subtree: true }); kept.observedBody = d.body; }
        \\  // One that the page took out of it, which has another document from there on.
        \\  { const d = parsed(plain); d.mark = 9; const p = d.getElementById('p'); p.mark = 10; p.addEventListener('told', () => heard.push('adopted')); kept.adopted = document.adoptNode(p); }
        \\};
        \\globalThis.wrong = () => {
        \\  const at = (name) => kept[name].ownerDocument, bad = [], is = (what, yes) => { if (!yes) bad.push(what); };
        \\  is('untouched', kept.untouched.body.ownerDocument === kept.untouched && kept.untouched.getElementById('p').ownerDocument === kept.untouched);
        \\  is('marked', kept.marked.mark === 1 && kept.marked.body.ownerDocument.mark === 1);
        \\  is('named', kept.named.first === kept.named.forms[0] && kept.named.forms[0].name === 'first' && 'first' in kept.named);
        \\  is('body', at('body').body === kept.body && at('body') === at('body') && at('body') instanceof HTMLDocument);
        \\  is('location', at('body').location === null && Object.hasOwn(at('body'), 'location') && Object.keys(at('body')).join() === 'location');
        \\  is('markedBody', at('markedBody').mark === 2);
        \\  is('keyBody', keys.get(at('keyBody')) === 3);
        \\  heard.length = 0; kept.heardBody.dispatchEvent(new Event('told', { bubbles: true })); is('heardBody', heard.length === 1);
        \\  is('otherBody', at('otherBody').own === 4);
        \\  is('namedBody', at('namedBody').first?.name === 'first' && Object.hasOwn(at('namedBody'), 'first') === Object.hasOwn(kept.named, 'first'));
        \\  is('laterBody', at('laterBody').later?.name === 'later');
        \\  is('range', kept.range.startContainer.id === 'p' && kept.range.startContainer.ownerDocument.mark === 5 && kept.range.toString() === 'a');
        \\  is('iterator', kept.iterator.root.mark === 6 && kept.iterator.root.body.ownerDocument === kept.iterator.root);
        \\  is('list', kept.list.length === 1 && kept.list[0].ownerDocument.mark === 7);
        \\  kept.observedBody.append('x'); is('observer', kept.observer.takeRecords().length === 1 && at('observedBody').mark === 8);
        \\  heard.length = 0; kept.adopted.dispatchEvent(new Event('told')); is('adopted', kept.adopted.ownerDocument === document && kept.adopted.mark === 10 && document.mark === undefined && heard.join() === 'adopted');
        \\  at('namedBody').forms[0].remove(); is('no name any more', at('namedBody').first === undefined && !('first' in at('namedBody')));
        \\  at('namedBody').body.insertAdjacentHTML('beforeend', '<form name=first></form>');
        \\  return bad.join();
        \\};
        \\'ok'
    );
    for (0..3) |_| {
        try ok(page.realm, "make(); 'ok'");
        for ([_]enum { young, full, none }{ .none, .young, .young, .young, .full, .young, .full }, 0..) |collection, i| {
            errdefer std.debug.print("after collection {d}, {t}\n", .{ i, collection });
            switch (collection) {
                .none => {},
                .young => try young(&page),
                .full => full(&page),
            }
            safePoint(&page);
            try ok(page.realm, "wrong() || 'ok'");
        }
    }
}

/// `document.location` is [LegacyUnforgeable]: an own property that nobody can take away or change.
const unforgeable =
    \\(() => {
    \\  const of = (d, what) => {
    \\    const p = Object.getOwnPropertyDescriptor(d, 'location');
    \\    if (!p || p.configurable || !p.enumerable || typeof p.get !== 'function' || typeof p.set !== 'function' || 'value' in p) return what + ': ' + JSON.stringify(p);
    \\    let threw = 0;
    \\    try { Object.defineProperty(d, 'location', { value: 1 }); } catch { threw++; }
    \\    if (!Reflect.deleteProperty(d, 'location')) threw++;
    \\    return threw === 2 && p.get.call(d) === d.location ? '' : what + ' can be forged';
    \\  };
    \\  const parsed = new DOMParser().parseFromString('<p></p>', 'text/html');
    \\  return of(document, 'the page') || of(parsed, 'a parsed one') || of(parsed.body.ownerDocument, 'the same again') || (parsed.location !== null ? 'a parsed one has a location' : '') || 'ok';
    \\})()
;

test "rows1: the location of a document cannot be forged: a page's, a frame's, one behind a navigation, and what an isolated world sees" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    const world = try page.world(7);
    const frame = try page.frameWithDocument();
    for (0..4) |i| {
        errdefer std.debug.print("round {d}\n", .{i});
        for ([_]runtime.Context{ page.realm, world, frame }) |realm| try ok(realm, unforgeable);
        // What each world puts on the page's document is its own.
        try ok(page.realm, "document.mark ??= 'the page'; document.mark === 'the page' ? 'ok' : document.mark");
        try ok(world, "document.mark ??= 'the world'; document.mark === 'the world' ? 'ok' : document.mark");
        if (i % 2 == 0) try young(&page) else full(&page);
        safePoint(&page);
    }
    const next = try page.replace();
    _ = try Page.giveDocument(next);
    try ok(next, unforgeable);
    try young(&page);
    safePoint(&page);
    try ok(next, unforgeable);
}

//! GitHub #650: what stands beside the JavaScript object of a platform object that was made a moment ago.
//!
//! Most objects a page makes it drops at once: an event, a set of headers, a matrix. The wrapper of each had, from the moment it was
//! made, an anchor on the C++ heap, an entry in V8's pointer table and a handle of V8's - and the next young collection took all three
//! back: about 1,000 of the 2,560 instructions of `new EventTarget()` with its end. A new object has none of them: the collection that
//! finds it alive gives it a handle, and an anchor if it holds something for script (engines/v8/young_objects.zig).
//!
//! What this file pins:
//! - an object that is dropped young never had an anchor, whether a constructor made it or a member of another object;
//! - one that lives has one from the first collection that finds it alive if it holds something for script, which the next full one asks
//!   the anchor for, and else none; and what has one gets no other;
//! - what a realm that is gone had goes with the full collection that finds it dead, though V8 had begun to mark for it before the objects of
//!   that realm had anything beside them;
//! - whatever stands beside it, it is what it is: its identity, its members, what script puts on it, what native code asks its record for;
//! - what a script writes in a number is never taken for one of the names the adapter gives such objects;
//! - an object whose realm or whose agent ends while it is young is let go of as any other: nothing leaks, and a member called on it
//!   later ends as on a foreign object, whoever has its place by then;
//! - a walk of thousands of steps, chosen by a seed, that makes, keeps, drops, changes and reads objects of many kinds through young
//!   and full collections, in several agents at once. A Debug build holds a weak handle of V8's beside each young object and compares
//!   V8's answer with the adapter's own at every young collection; this is what brings them enough to compare.

const std = @import("std");
const poisoning = @import("root").poisoning;
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;
const test_process = @import("test_process.zig");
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

/// Whether this build's adapter has young objects: -Dv8-young-objects. With none, every wrapper has all that stands beside one from the
/// start, and the rest of this file holds as it is.
fn haveYoung() bool {
    // hasdecl: the adapter's own name for it, which the commit before this file's fix has not
    return if (@hasDecl(v8, "young_objects")) v8.young_objects.enabled else true;
}

test "node650: this is the V8 that the young objects were read from, by V8's own name for it" {
    if (!haveYoung()) return error.SkipZigTest;
    // An archive's own name has more ("15.7.112.43-3", the third build of that V8): V8's has not, and it is V8's that decides.
    const named = std.mem.span(ffi.v8_V8_GetVersion());
    errdefer std.debug.print("V8 is {s}\n", .{named});
    var numbers: [4]u64 = undefined;
    var at: usize = 0;
    for (&numbers, 0..) |*number, i| {
        const from = at;
        while (at < named.len and std.ascii.isDigit(named[at])) at += 1;
        number.* = try std.fmt.parseInt(u64, named[from..at], 10);
        if (i < 3) try testing.expectEqual('.', named[at]);
        at += 1;
    }
    try testing.expectEqual([4]u64{ 15, 7, 112, 43 }, numbers);
    try testing.expectEqual(v8.v8_layout.versionNumber(numbers[0], numbers[1], numbers[2], numbers[3]), v8.v8_layout.v8_version);
}

/// How many wrappers have pointed at an anchor so far, a new one or a spare one.
fn anchorsGiven() !i64 {
    return try counter("node_anchors_made") + try counter("node_anchors_reused");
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

/// Two young collections and the ends of what they found.
fn settle(page: *const Page) !void {
    try young(page);
    try young(page);
    safePoint(page);
}

/// Objects of interfaces with every kind of record: one V8 would drop in a young collection and one it would not (an event), one that
/// traces what it holds and one that holds nothing, one whose wrapper has fields for the edges to its parts.
const made_by_constructors = [_][]const u8{
    "new EventTarget()",
    "new Event('x')",
    "new Event('x', { bubbles: true })",
    "new CustomEvent('x', { detail: i })",
    "new MouseEvent('x')",
    "new KeyboardEvent('x')",
    "new FormData()",
    "new Headers()",
    // (One of three dimensions: one of six numbers is numbers in the JavaScript object, with no record at all.)
    "new DOMMatrix([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, i + 2, 0, 0, 0, 0, 1])",
    "new Range()",
    "new AbortController()",
    "new TextDecoder()",
    "new DataTransfer()",
    "new URLSearchParams()",
    "new URL('https://example.com/a/b?c=d#e')",
    "new MutationObserver(() => {})",
    "new CSSStyleSheet()",
};

test "node650: an object that is dropped young never had an anchor, and one that lives gets it once, from the collection that finds it alive" {
    if (!haveYoung()) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    for (made_by_constructors) |make| {
        errdefer std.debug.print("{s}\n", .{make});
        var source: [512]u8 = undefined;
        // The first of a realm is made the long way.
        try ok(page.realm, try std.fmt.bufPrint(&source, "for (let i = 0; i < 3; i++) {s}; globalThis.kept = null; 'ok'", .{make}));
        try settle(&page);
        const records = try counter("wrapper_cache_entries");
        const before = try anchorsGiven();
        try ok(page.realm, try std.fmt.bufPrint(&source, "(() => {{ for (let i = 0; i < 300; i++) {s}; }})(); 'ok'", .{make}));
        const as_made = try anchorsGiven() - before;
        errdefer std.debug.print("{d} anchors for 300 that were dropped, before a collection\n", .{as_made});
        try testing.expect(as_made <= 4);
        try settle(&page);
        // The last few a loop made may be named by a register still.
        const dropped = try anchorsGiven() - before;
        errdefer std.debug.print("{d} anchors for 300 that were dropped, after it\n", .{dropped});
        try testing.expect(dropped <= 8);
        try testing.expect(try counter("wrapper_cache_entries") <= records + 8);

        // A hundred that live. A full collection asks their anchors for the nodes and values that their objects hold, those of an interface
        // whose objects hold any: they have them from the first that finds them alive.
        const kept_before = try anchorsGiven();
        try ok(page.realm, try std.fmt.bufPrint(&source, "globalThis.kept = Array.from({{ length: 100 }}, (_, i) => {s}); globalThis.first = kept[0]; 'ok'", .{make}));
        try testing.expect(try anchorsGiven() - kept_before <= 4);
        const holds = (try page_mod.platformObject(page.realm, "first")).vtable.trace_held_nodes != null;
        try young(&page);
        const lived = try anchorsGiven() - kept_before;
        errdefer std.debug.print("{d} anchors for 100 that were kept, and hold {s} for script\n", .{ lived, if (holds) "something" else "nothing" });
        if (holds) try testing.expect(lived >= 100 and lived <= 108) else try testing.expect(lived <= 4);
        try young(&page);
        full(&page);
        try young(&page);
        full(&page);
        try testing.expectEqual(lived, try anchorsGiven() - kept_before);
        try ok(page.realm, "first === kept[0] && new Set(kept).size === 100 && kept.every((o) => Object.prototype.toString.call(o) === Object.prototype.toString.call(first)) ? 'ok' : 'they are others now'");
        // And they go like any other.
        try ok(page.realm, "kept = null; first = null; 'ok'");
        full(&page);
        safePoint(&page);
        try testing.expect(try counter("wrapper_cache_entries") <= records + 12);
    }
}

test "node650: an object that native code makes and script drops never had an anchor either" {
    if (!haveYoung()) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.p = document.body.appendChild(document.createElement('p')); p.append('a', document.createElement('b')); globalThis.range = document.createRange(); range.setStart(p, 0); range.setEnd(p, 1); 'ok'");
    for ([_][]const u8{
        "document.createEvent('Event')",
        "document.createTreeWalker(document.body)",
        "document.createNodeIterator(document.body)",
        "document.querySelectorAll('b')",
        "range.cloneRange()",
        "document.implementation",
    }) |make| {
        errdefer std.debug.print("{s}\n", .{make});
        var source: [512]u8 = undefined;
        try ok(page.realm, try std.fmt.bufPrint(&source, "for (let i = 0; i < 3; i++) {s}; 'ok'", .{make}));
        try settle(&page);
        const before = try anchorsGiven();
        try ok(page.realm, try std.fmt.bufPrint(&source, "(() => {{ for (let i = 0; i < 300; i++) {s}; }})(); 'ok'", .{make}));
        try settle(&page);
        const given = try anchorsGiven() - before;
        errdefer std.debug.print("{d} anchors for 300\n", .{given});
        try testing.expect(given <= 8);
    }
}

test "node650: a kept object that is asked again and again gets its anchor" {
    if (!haveYoung()) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "for (let i = 0; i < 3; i++) new Headers(); globalThis.h = new Headers({ a: '1' }); let n = 0; for (let i = 0; i < 20; i++) n += h.has('a'); n === 20 ? 'ok' : 'no'");
    const before = try anchorsGiven();
    try ok(page.realm, "n = 0; for (let i = 0; i < 2000; i++) n += h.has('a') + (h.get('a') === '1'); n === 4000 ? 'ok' : 'no'");
    try testing.expectEqual(before + 1, try anchorsGiven());
    try young(&page);
    try ok(page.realm, "h.append('b', '2'); [...h].length === 2 ? 'ok' : 'no'");
}

test "node650: a full collection asks each object for what it holds, whatever stood beside it before, and takes the dead" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "new EventTarget(); new FormData(); new Event('x'); globalThis.kept = []; 'ok'");
    for (0..4) |round| {
        full(&page);
        safePoint(&page);
        const records = try counter("wrapper_cache_entries");
        // An event's listeners hold what they close over: the edge from the anchor, which a full collection asks.
        try ok(page.realm,
            \\kept = []; for (let i = 0; i < 200; i++) { new EventTarget(); new FormData(); const e = new Event('x'); if (i % 4) continue;
            \\  const t = new EventTarget(); let n = 0; const held = { n: i }; t.addEventListener('x', () => { n += held.n; }); t.count = () => n; kept.push(t, e); } 'ok'
        );
        if (round % 2 == 1) try young(&page);
        full(&page);
        safePoint(&page);
        const left = try counter("wrapper_cache_entries") - records;
        errdefer std.debug.print("round {d}: {d} records left for the 100 that are kept\n", .{ round, left });
        try testing.expect(left >= 100 and left <= 112);
        try ok(page.realm,
            \\for (let i = 0; i < kept.length; i += 2) { kept[i].dispatchEvent(kept[i + 1]); if (kept[i].count() !== i * 2) throw new Error(`${i}: ${kept[i].count()}`); }
            \\'ok'
        );
        try ok(page.realm, "kept = []; 'ok'");
    }
}

/// How many realms V8 has: those that something reaches, as of the last full collection.
fn realms(page: *const Page) usize {
    var count: usize = 0;
    ffi.v8_Isolate_GetContextCounts(isolateOf(page), &count, null);
    return count;
}

test "node650: a realm that is gone goes with the next full collection, whatever stood beside its objects when V8 began to mark" {
    // What V8 marks while it is marking lives until the full collection after that one, and all that it leads to: an object that gets its
    // anchor then keeps its realm so. A page that loads one frame after the other had a third more memory for that, by each frame's
    // CustomElementRegistry. With and without a young collection that finds the objects alive.
    var left: [2]usize = undefined;
    for ([_]bool{ false, true }, &left) |lived, *there| {
        var queue = DeferredTeardown.init(testing.allocator);
        defer queue.deinit();
        var page = try Page.makeWithQueue(.{}, &queue);
        defer page.end();
        full(&page);
        safePoint(&page);
        const before = realms(&page);
        for (0..10) |_| {
            const frame = try page.childRealm();
            // (The second of an interface in a realm is young, the first says how.)
            try ok(frame, "globalThis.d = new Document(); d.append(d.createElement('p')); globalThis.p = d.firstChild; d.createRange(); globalThis.range = d.createRange(); range.selectNodeContents(p); new EventTarget(); globalThis.target = new EventTarget(); target.onx = target; 'ok'");
            if (lived) try young(&page);
            // Script may hold its window still: it is there until the collector takes it.
            engine.destroyWindowRealm(frame, .navigable_destroyed);
        }
        safePoint(&page);
        try testing.expect(realms(&page) >= before + 10);
        const collections = try counter("full_gc_count");
        try testing.expect(ffi.v8_test_Isolate_StartIncrementalMarking(isolateOf(&page)));
        // V8 ends what it has begun in place of the next young collection.
        ffi.v8_test_Isolate_MinorGC(isolateOf(&page), 1);
        try testing.expectEqual(collections + 1, try counter("full_gc_count"));
        there.* = realms(&page) - before;
    }
    errdefer std.debug.print("of 10 realms {d} are there after the collection that ended them, {d} where a young one had found their objects alive\n", .{ left[0], left[1] });
    try testing.expectEqual([2]usize{ 0, 0 }, left);
}

test "node650: a young object is what it is afterwards: its members, its identity, what script puts on it and what is done with it" {
    var page = try Page.make();
    defer page.end();
    for (0..3) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try ok(page.realm,
            \\(() => {
            \\  const same = (a, b, what) => { if (!Object.is(a, b)) throw new Error(`${what}: ${String(a)} is not ${String(b)}`); };
            \\  const throws = (f, what) => { try { f(); } catch (e) { if (e instanceof TypeError) return; throw e; } throw new Error(`${what} does not throw`); };
            \\  // Named from the outside: as an event's target, in a list of observers, as an argument.
            \\  const t = new EventTarget(); let seen = null; t.addEventListener('x', (e) => { seen = e; same(e.target, t, 'target'); same(e.currentTarget, t, 'currentTarget'); same(e.composedPath()[0], t, 'path'); });
            \\  const e = new Event('x', { cancelable: true }); t.dispatchEvent(e); same(seen, e, 'the event'); same(e.target, t, 'target after');
            \\  const parts = new CustomEvent('y', { detail: t }); same(parts.detail, t, 'detail');
            \\  // What script puts on it, in it and beside it.
            \\  const h = new Headers({ a: '1' }); h.own = t; h[Symbol.for('s')] = e; const map = new WeakMap([[h, 7]]); const set = new Set([h]); same(h.own, t, 'an own property'); same(map.get(h), 7, 'a WeakMap'); same(set.has(h), true, 'a Set'); same(h.get('a'), '1', 'get');
            \\  const f = new FormData(); Object.setPrototypeOf(f, null); throws(() => f.append('a', 'b'), 'no prototype'); FormData.prototype.append.call(f, 'a', 'b'); same(FormData.prototype.get.call(f, 'a'), 'b', 'another prototype');
            \\  const frozen = Object.freeze(new URLSearchParams('a=1')); frozen.append('b', '2'); same(String(frozen), 'a=1&b=2', 'a frozen one');
            \\  // Its parts, each the same at every read.
            \\  const c = new AbortController(); same(c.signal, c.signal, 'signal'); c.signal.onabort = () => { seen = 'aborted'; }; c.abort(); same(seen, 'aborted', 'onabort'); same(c.signal.aborted, true, 'aborted');
            \\  const u = new URL('https://a.test/?q=1'); same(u.searchParams, u.searchParams, 'searchParams'); u.searchParams.set('q', '2'); same(u.href, 'https://a.test/?q=2', 'href');
            \\  // Another interface's member, an argument of another interface, an heir of a page's own, a Proxy.
            \\  throws(() => Headers.prototype.get.call(t, 'a'), 'another interface'); throws(() => t.dispatchEvent(h), 'an argument of another interface'); throws(() => EventTarget.prototype.addEventListener.call({}, 'x', null), 'an ordinary object');
            \\  class Heir extends EventTarget { constructor() { super(); this.mine = 1; } } const heir = new Heir(); heir.addEventListener('z', () => { seen = heir; }); heir.dispatchEvent(new Event('z')); same(seen, heir, 'an heir');
            \\  class Fails extends EventTarget { constructor() { super(); throw new TypeError('no'); } } for (let i = 0; i < 20; i++) throws(() => new Fails(), 'a constructor that throws after the object was made');
            \\  throws(() => new Event(), 'no argument'); throws(() => new Event('x', { get bubbles() { throw new TypeError('no'); } }), 'a getter that throws'); throws(() => new URL('no url'), 'no URL');
            \\  throws(() => new Proxy(t, {}).addEventListener('x', null), 'a Proxy');
            \\  // Copies.
            \\  const m = structuredClone(new DOMMatrix([1, 2, 3, 4, 5, 6])); same(m.f, 6, 'a clone'); throws(() => { try { structuredClone(t); } catch (e) { same(e.name, 'DataCloneError', 'no clone'); throw new TypeError(''); } }, 'structuredClone');
            \\  const r = new Range(); r.selectNode(document.documentElement); const r2 = r.cloneRange(); same(r2.startContainer, document, 'a range'); same(r.compareBoundaryPoints(Range.START_TO_START, r2), 0, 'two ranges');
            \\  const o = new MutationObserver(() => {}); o.observe(document, { subtree: true, childList: true }); o.disconnect();
            \\  globalThis.held = { t, e, h, f, frozen, c, u, heir, m, r, map, signal: c.signal, params: u.searchParams };
            \\})(); 'ok'
        );
        // Read after each kind of collection.
        if (round == 0) try young(&page);
        if (round == 1) full(&page);
        try ok(page.realm,
            \\(() => {
            \\  const same = (a, b, what) => { if (!Object.is(a, b)) throw new Error(`${what}: ${String(a)} is not ${String(b)}`); };
            \\  const { t, e, h, f, frozen, c, u, heir, m, r, map, signal, params } = held;
            \\  same(e.target, t, 'target'); same(h.own, t, 'an own property'); same(map.get(h), 7, 'a WeakMap'); same(h[Symbol.for('s')], e, 'a symbol'); same(FormData.prototype.get.call(f, 'a'), 'b', 'a form'); same(String(frozen), 'a=1&b=2', 'a frozen one');
            \\  same(c.signal, signal, 'signal'); same(u.searchParams, params, 'searchParams'); same(heir.mine, 1, 'an heir'); same(m.f, 6, 'a clone'); same(r.startContainer, document, 'a range');
            \\  let n = 0; t.addEventListener('w', () => n++); t.dispatchEvent(new Event('w')); same(n, 1, 'a listener');
            \\})(); 'ok'
        );
    }
}

test "node650: native code that keeps a young object keeps it through every collection, and lets it go" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    for ([_][]const u8{ "new EventTarget()", "new Event('x')", "new FormData()", "new MutationObserver(() => {})", "new URLSearchParams('a=1')" }) |make| {
        errdefer std.debug.print("{s}\n", .{make});
        var source: [256]u8 = undefined;
        try ok(page.realm, try std.fmt.bufPrint(&source, "{s}; {s}; 'ok'", .{ make, make }));
        try settle(&page);
        full(&page);
        safePoint(&page);
        const records = try counter("wrapper_cache_entries");
        try ok(page.realm, try std.fmt.bufPrint(&source, "globalThis.one = {s}; one.mark = 'mine'; 'ok'", .{make}));
        const instance = try page_mod.platformObject(page.realm, "one");
        engine.keepPlatformObjectAlive(instance);
        try page_mod.dropGlobal(page.realm, "one");
        try young(&page);
        try young(&page);
        full(&page);
        safePoint(&page);
        try testing.expect(try counter("wrapper_cache_entries") >= records + 1);
        // The same object: what script put on it is there.
        try page_mod.setGlobal(page.realm, "one", @ptrCast(try v8.conversions.instanceToV8Checked(isolateOf(&page), instance)));
        try ok(page.realm, "one.mark === 'mine' ? 'ok' : 'another object'");
        engine.releasePlatformObject(instance);
        try page_mod.dropGlobal(page.realm, "one");
        full(&page);
        safePoint(&page);
        full(&page);
        safePoint(&page);
        try testing.expect(try counter("wrapper_cache_entries") <= records);
    }
}

test "node650: a number a page writes is no young object's name" {
    var page = try Page.make();
    defer page.end();
    // A rectangle's numbers are its fields', the last one where such a name would be: thousands of live objects have names in this range.
    try ok(page.realm,
        \\globalThis.alive = Array.from({ length: 2000 }, (_, i) => i % 2 ? new EventTarget() : new Headers());
        \\let taken = 0; const f = () => {};
        \\for (let i = 0; i < 4000; i++) for (const n of [-1 - i, i, -(2 ** 30) + i, -0.5 - i]) {
        \\  for (const forged of [new DOMRect(n, n, n, n), new DOMPoint(n, n, n, n)]) {
        \\    try { EventTarget.prototype.addEventListener.call(forged, 'x', f); taken++; } catch (e) { if (!(e instanceof TypeError)) throw e; }
        \\    if (i % 64 === 0) try { alive[1].dispatchEvent(forged); taken++; } catch (e) { if (!(e instanceof TypeError)) throw e; }
        \\  }
        \\}
        \\taken === 0 ? 'ok' : `${taken} calls took a rectangle for another object`
    );
}

test "node650: a realm that ends with young objects lets go of them, and a member called on one afterwards ends as on a foreign object" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "globalThis.places = null; new EventTarget(); new Headers(); 'ok'");
    for ([_]enum { none, short, long }{ .none, .short, .long }) |collection| {
        errdefer std.debug.print("with {t} collection before the realm's end\n", .{collection});
        const frame = try page.childRealm();
        var ended = false;
        defer if (!ended) engine.destroyWindowRealm(frame, .global_detached);
        try ok(frame, "globalThis.theirs = []; for (let i = 0; i < 300; i++) { theirs.push(new EventTarget(), new Headers({ a: String(i) }), new Event('x')); new Event('y'); } 'ok'");
        const theirs = try page_mod.global(frame, "theirs");
        try page_mod.setGlobal(page.realm, "theirs", theirs);
        ffi.v8_Global_Dispose(theirs);
        switch (collection) {
            .none => {},
            .short => try young(&page),
            .long => full(&page),
        }
        engine.destroyWindowRealm(frame, .global_detached);
        ended = true;
        // Others take their places.
        try ok(page.realm,
            \\globalThis.places = Array.from({ length: 1000 }, (_, i) => i % 2 ? new EventTarget() : new Headers({ a: 'mine' }));
            \\globalThis.answered = 0;
            \\for (let i = 0; i < theirs.length; i += 3) {
            \\  for (const call of [() => EventTarget.prototype.addEventListener.call(theirs[i], 'x', () => {}), () => Headers.prototype.get.call(theirs[i + 1], 'a'), () => Object.getOwnPropertyDescriptor(Event.prototype, 'type').get.call(theirs[i + 2])]) {
            \\    try { call(); answered++; } catch (e) { if (e.name !== 'TypeError') throw e; }
            \\  }
            \\}
            \\answered === 0 ? 'ok' : `${answered} calls were answered for an object of a realm that ended`
        );
        try young(&page);
        full(&page);
        try ok(page.realm, "places.every((o, i) => i % 2 ? (o.addEventListener('x', null), true) : o.get('a') === 'mine') ? (theirs = null, places = null, 'ok') : 'a place answered for another'");
        safePoint(&page);
    }
}

/// One agent on a thread of its own, with a realm that has no document, and nothing of another's.
const Agent = struct {
    allocator: std.mem.Allocator,
    seed: u64,
    rounds: u32,
    failure: ?anyerror = null,

    const Host = struct {
        fn window(r: runtime.Context, _: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
            const self: *Agent = @ptrCast(@alignCast(host.?));
            return interfaces.Window.init(self.allocator, r) catch null;
        }
    };

    const no_hooks: engine.HostHooks = .{};

    fn run(self: *Agent) void {
        self.steps() catch |err| {
            self.failure = err;
        };
    }

    fn eval(self: *Agent, realm: runtime.Context, source: []const u8) !void {
        const Said = struct {
            count: usize = 0,

            fn report(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
                const said: *@This() = @ptrCast(@alignCast(host.?));
                said.count += 1;
                std.debug.print("reported: {s}\n", .{info.message});
            }
        };
        var said: Said = .{};
        const answer = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, self.allocator, .{ .report = Said.report, .host = &said });
        defer self.allocator.free(answer);
        if (said.count != 0) return error.ScriptThrew;
        if (!std.mem.eql(u8, "ok", answer)) {
            std.debug.print("seed {d}: {s}\n", .{ self.seed, answer });
            return error.WrongAnswer;
        }
    }

    fn steps(self: *Agent) !void {
        var scope = runtime.BrowserScope.init(self.allocator);
        defer scope.deinit();
        var queue = DeferredTeardown.init(self.allocator);
        defer queue.deinit();
        const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .deferred_teardown = &queue, .allocator = self.allocator });
        defer engine.destroyAgent(agent);
        const isolate: *ffi.Isolate = @ptrCast(@alignCast(agent));
        const realm = try engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = self.allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://walk.test",
            .browser_scope = &scope,
            .create_global_object = Host.window,
            .host = self,
        });
        defer engine.destroyWindowRealm(realm, .global_detached);
        try self.eval(realm, the_walk);
        var random = std.Random.DefaultPrng.init(self.seed);
        for (0..self.rounds) |round| {
            var source: [64]u8 = undefined;
            try self.eval(realm, try std.fmt.bufPrint(&source, "walk({d}, 160)", .{random.random().int(u31)}));
            switch (random.random().uintLessThan(u8, 10)) {
                0...4 => ffi.v8_test_Isolate_MinorGC(isolate, random.random().intRangeAtMost(u32, 1, 3)),
                5 => ffi.v8_test_Isolate_CollectWithoutDrain(isolate),
                6 => _ = ffi.v8_test_Isolate_StartIncrementalMarking(isolate),
                else => {},
            }
            if (random.random().boolean()) _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
            errdefer std.debug.print("seed {d}, round {d}\n", .{ self.seed, round });
        }
        // The last one's objects are young when the realm ends.
    }

    /// `walk(seed, steps)`: a page's worth of objects of a dozen kinds, each with what is to be true of it.
    const the_walk =
        \\(() => {
        \\  const same = (a, b, what) => { if (!Object.is(a, b)) throw new Error(`${what}: ${String(a)} is not ${String(b)}`); };
        \\  const kinds = [
        \\    { make: (n) => new Event('t' + n, { cancelable: n % 2 === 0 }), check: (o, n) => { same(o.type, 't' + n, 'type'); same(o.cancelable, n % 2 === 0, 'cancelable'); } },
        \\    { make: (n) => new CustomEvent('c' + n, { detail: { n } }), check: (o, n) => { same(o.type, 'c' + n, 'type'); same(o.detail.n, n, 'detail'); } },
        \\    { make: (n) => { const t = new EventTarget(); t.heard = 0; t.addEventListener('e', (e) => { t.heard += n; same(e.target, t, 'target'); }); return t; }, check: (o, n) => { const had = o.heard; o.dispatchEvent(new Event('e')); same(o.heard, had + n, 'heard'); } },
        \\    { make: (n) => { const f = new FormData(); f.append('n', String(n)); return f; }, check: (o, n) => same(o.get('n'), String(n), 'a form') },
        \\    { make: (n) => new Headers({ n: String(n) }), check: (o, n) => same(o.get('n'), String(n), 'headers') },
        \\    { make: (n) => new URLSearchParams('n=' + n), check: (o, n) => same(o.get('n'), String(n), 'params') },
        \\    { make: (n) => new URL('https://walk.test/?n=' + n), check: (o, n) => { same(o.searchParams, o.searchParams, 'searchParams'); same(o.searchParams.get('n'), String(n), 'a URL'); } },
        \\    { make: (n) => { const c = new AbortController(); if (n % 3 === 0) c.kept = c.signal; if (n % 5 === 0) c.abort(n); return c; }, check: (o, n) => { same(o.signal.aborted, n % 5 === 0, 'aborted'); if (n % 5 === 0) same(o.signal.reason, n, 'reason'); if (n % 3 === 0) same(o.kept, o.signal, 'signal'); } },
        \\    { make: (n) => new DOMMatrix([n, 0, 0, 1, 0, n + 1]), check: (o, n) => { same(o.a, n, 'a'); same(o.f, n + 1, 'f'); } },
        \\    { make: (n) => new TextDecoder(n % 2 ? 'utf-8' : 'utf-16le'), check: (o, n) => same(o.encoding, n % 2 ? 'utf-8' : 'utf-16le', 'encoding') },
        \\    { make: (n) => new MouseEvent('m', { clientX: n }), check: (o, n) => same(o.clientX, n, 'clientX') },
        \\    { make: (n) => class extends EventTarget { n = n; }, check: (o, n) => { const t = new o(); same(t.n, n, 'an heir'); t.dispatchEvent(new Event('x')); } },
        \\  ];
        \\  const slots = new Array(96).fill(null); const ages = new WeakMap();
        \\  globalThis.walk = (seed, steps) => {
        \\    let s = seed >>> 0; const upTo = (n) => { s = (Math.imul(s, 1664525) + 1013904223) >>> 0; return (s >>> 8) % n; };
        \\    for (let i = 0; i < steps; i++) {
        \\      const at = upTo(slots.length), slot = slots[at], n = upTo(100000);
        \\      switch (upTo(9)) {
        \\        case 0: case 1: case 2: { const kind = kinds[upTo(kinds.length)], o = kind.make(n); slots[at] = { kind, n, o }; ages.set(o, n); break; }
        \\        case 3: slots[at] = null; break;
        \\        case 4: for (let j = upTo(12); j >= 0; j--) kinds[upTo(kinds.length)].make(j); break;
        \\        case 5: if (slot) { slot.kind.check(slot.o, slot.n); same(ages.get(slot.o), slot.n, 'a WeakMap'); } break;
        \\        case 6: if (slot && typeof slot.o === 'object') { slot.o['p' + upTo(4)] = slot; if (upTo(4) === 0) Object.setPrototypeOf(slot.o, Object.create(Object.getPrototypeOf(slot.o))); } break;
        \\        case 7: { let garbage = []; for (let j = upTo(400); j >= 0; j--) garbage.push({ j, a: [j] }); break; }
        \\        case 8: { const other = slots[upTo(slots.length)]; if (slot && other) slot.other = other; break; }
        \\      }
        \\    }
        \\    for (const slot of slots) if (slot) { slot.kind.check(slot.o, slot.n); same(ages.get(slot.o), slot.n, 'a WeakMap'); }
        \\    return 'ok';
        \\  };
        \\  return 'ok';
        \\})()
    ;
};

test "node650: a walk of thousands of steps makes, keeps, drops and changes young objects through young and full collections, in three agents at once" {
    test_process.start();
    interfaces.process_hooks.startHooksForTest();
    var allocators: [3]poisoning.DebugAllocator(.{}) = @splat(.init);
    var agents: [allocators.len]Agent = undefined;
    var threads: [allocators.len]std.Thread = undefined;
    const seed = testing.random_seed;
    errdefer std.debug.print("the test's seed: {d}\n", .{seed});
    for (&agents, &allocators, 0..) |*agent, *allocator, i| agent.* = .{ .allocator = allocator.allocator(), .seed = @as(u64, seed) +% i * 7919, .rounds = 40 };
    for (&threads, &agents) |*thread, *agent| thread.* = try std.Thread.spawn(.{ .stack_size = 16 * 1024 * 1024 }, Agent.run, .{agent});
    for (threads) |thread| thread.join();
    for (agents) |agent| if (agent.failure) |err| return err;
    for (&allocators) |*allocator| try testing.expectEqual(.ok, allocator.deinit());
}

test "node650: an agent that ends with young objects, and before any collection, leaves nothing behind" {
    test_process.start();
    interfaces.process_hooks.startHooksForTest();
    var allocator: poisoning.DebugAllocator(.{}) = .init;
    var agent: Agent = .{ .allocator = allocator.allocator(), .seed = 1, .rounds = 1 };
    const thread = try std.Thread.spawn(.{ .stack_size = 16 * 1024 * 1024 }, Agent.run, .{&agent});
    thread.join();
    if (agent.failure) |err| return err;
    try testing.expectEqual(.ok, allocator.deinit());
}

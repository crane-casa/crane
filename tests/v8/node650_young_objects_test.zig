//! GitHub #650: what stands beside the JavaScript object of a platform object that was made a moment ago.
//!
//! Most objects a page makes it drops at once: an event, a set of headers, a matrix. The wrapper of each had, from the moment it was
//! made, an anchor on the C++ heap, an entry in V8's pointer table and a handle of V8's - and the next young collection took all three
//! back: about 1,000 of the 2,560 instructions of `new EventTarget()` with its end. A new object has none of them: the collection that
//! finds it alive gives it all three (engines/v8/young_objects.zig).
//!
//! What this file pins:
//! - an object that is dropped young never had an anchor, whether a constructor made it or a member of another object;
//! - one that lives has one from the first collection that finds it alive, and gets no other;
//! - what a realm that is gone had goes with the full collection that finds it dead, though V8 had begun to mark for it before the objects of
//!   that realm had anything beside them;
//! - whatever stands beside it, it is what it is: its identity, its members, what script puts on it, what native code asks its record for;
//! - a member finds the object that it is called on again and again by its address, and one of many that are asked by turns gets its anchor;
//! - what a script writes in a number is never taken for one of the names the adapter gives such objects;
//! - an object whose realm or whose agent ends while it is young is let go of as any other: nothing leaks, and a member called on it
//!   later ends as on a foreign object, whoever has its place by then;
//! - all of it in a page that has an isolated world, too, as every page has that a DevTools client drives: an object's wrapper there is made
//!   while the page's is young, and each keeps the other, with what its script put on it;
//! - a walk of thousands of steps, chosen by a seed, that makes, keeps, drops, changes and reads objects of many kinds through young
//!   and full collections, in several agents at once: in a page that is navigated, in its frames, which come and go, in an isolated
//!   world, with objects that one realm has of another, and with those that the page and the world have a wrapper of each. A Debug build
//!   holds a weak handle of V8's beside each young object and compares V8's answer with the adapter's own at every young collection; this
//!   is what brings them enough to compare.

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
    // An archive's own name has more ("16.0.141.32-2", the second build of that V8): V8's has not, and it is V8's that decides.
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
    try testing.expectEqual([4]u64{ 16, 0, 141, 32 }, numbers);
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

/// The platform object that `globalThis[name]` of `realm` is. BORROWED: whoever wraps it has it.
fn instanceIn(realm: runtime.Context, name: []const u8) !*runtime.Instance {
    const value = try page_mod.global(realm, name);
    defer ffi.v8_Global_Dispose(value);
    return engine.convertToPlatformObject(realm, runtime.JSValue.fromHandle(@ptrCast(value))) orelse error.NoPlatformObject;
}

/// `realm`'s script gets `instance` as `globalThis[name]`, as a member of the platform hands it one: its world's own wrapper.
fn giveTo(realm: runtime.Context, name: []const u8, instance: *runtime.Instance) !void {
    const global = try page_mod.global(realm, "globalThis");
    defer ffi.v8_Global_Dispose(global);
    try engine.setProperty(realm, runtime.JSValue.fromHandle(@ptrCast(global)), name, .{ .instance = instance });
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
    try onlyTheLivingHaveAnchors(&page);
}

test "node650: so it is in a page that has an isolated world, as every page has that a DevTools client drives" {
    if (!haveYoung()) return error.SkipZigTest;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    _ = try page.world(1);
    try onlyTheLivingHaveAnchors(&page);
}

fn onlyTheLivingHaveAnchors(page: *Page) !void {
    for (made_by_constructors) |make| {
        errdefer std.debug.print("{s}\n", .{make});
        var source: [512]u8 = undefined;
        // The first of a realm is made the long way.
        try ok(page.realm, try std.fmt.bufPrint(&source, "for (let i = 0; i < 3; i++) {s}; globalThis.kept = null; 'ok'", .{make}));
        try settle(page);
        const records = try counter("wrapper_cache_entries");
        const before = try anchorsGiven();
        try ok(page.realm, try std.fmt.bufPrint(&source, "(() => {{ for (let i = 0; i < 300; i++) {s}; }})(); 'ok'", .{make}));
        const as_made = try anchorsGiven() - before;
        errdefer std.debug.print("{d} anchors for 300 that were dropped, before a collection\n", .{as_made});
        try testing.expect(as_made <= 4);
        try settle(page);
        // The last few a loop made may be named by a register still.
        const dropped = try anchorsGiven() - before;
        errdefer std.debug.print("{d} anchors for 300 that were dropped, after it\n", .{dropped});
        try testing.expect(dropped <= 8);
        try testing.expect(try counter("wrapper_cache_entries") <= records + 8);

        // A hundred that live have theirs from the first collection that finds them alive, a young one.
        const kept_before = try anchorsGiven();
        try ok(page.realm, try std.fmt.bufPrint(&source, "globalThis.kept = Array.from({{ length: 100 }}, (_, i) => {s}); globalThis.first = kept[0]; 'ok'", .{make}));
        try testing.expect(try anchorsGiven() - kept_before <= 4);
        try young(page);
        const lived = try anchorsGiven() - kept_before;
        errdefer std.debug.print("{d} anchors for 100 that were kept\n", .{lived});
        try testing.expect(lived >= 100 and lived <= 108);
        try young(page);
        full(page);
        try young(page);
        full(page);
        try testing.expectEqual(lived, try anchorsGiven() - kept_before);
        try ok(page.realm, "first === kept[0] && new Set(kept).size === 100 && kept.every((o) => Object.prototype.toString.call(o) === Object.prototype.toString.call(first)) ? 'ok' : 'they are others now'");
        // And they go like any other.
        try ok(page.realm, "kept = null; first = null; 'ok'");
        full(page);
        safePoint(page);
        try testing.expect(try counter("wrapper_cache_entries") <= records + 12);
    }
}

test "node650: an isolated world gets its wrapper of an object while the page's is young, and each keeps the other, with what its script put on it" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    const world = try page.world(1);
    for ([_][]const u8{ "new EventTarget()", "new Event('x')", "new CustomEvent('x', { detail: {} })", "new Headers()", "new AbortController()", "new FormData()", "new Range()" }) |make| {
        var source: [256]u8 = undefined;
        for (0..6) |round| {
            errdefer std.debug.print("{s}, round {d}\n", .{ make, round });
            // The first of a realm is made the long way, and so is the first behind a full collection that has moved what the constructor is
            // known by (plain_object_wrap.zig `Constructor.map`).
            try ok(page.realm, try std.fmt.bufPrint(&source, "for (let i = 0; i < 3; i++) {s}; 'ok'", .{make}));
            try settle(&page);
            const anchors = try anchorsGiven();
            try ok(page.realm, try std.fmt.bufPrint(&source, "globalThis.made = {s}; made.put = 'by the page'; 'ok'", .{make}));
            if (haveYoung()) try testing.expectEqual(anchors, try anchorsGiven());
            const instance = try instanceIn(page.realm, "made");
            try giveTo(world, "made", instance);
            try ok(world, "made.put === undefined ? (made.put = 'by the world', 'ok') : 'both have one object'");
            // One of them lets go of it, and has it again from the platform when a collection has come by.
            const one, const by = if (round % 2 == 0) .{ page.realm, "the page" } else .{ world, "the world" };
            try ok(one, "made = null; 'ok'");
            switch (round / 2) {
                0 => try young(&page),
                1 => try settle(&page),
                else => full(&page),
            }
            safePoint(&page);
            try giveTo(one, "made", instance);
            try ok(one, try std.fmt.bufPrint(&source, "made.put === 'by {s}' ? 'ok' : 'it has lost what was on it'", .{by}));
            // Both let go: it ends with a collection, as any other.
            const records = try counter("wrapper_cache_entries");
            for ([_]runtime.Context{ page.realm, world }) |realm| try ok(realm, "made = null; 'ok'");
            full(&page);
            safePoint(&page);
            try testing.expect(try counter("wrapper_cache_entries") <= records - 2);
        }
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

test "node650: an object that is asked again and again is found by its address until it gets its anchor, and so does each of many that are asked by turns" {
    if (!haveYoung()) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "for (let i = 0; i < 3; i++) new Headers(); globalThis.h = new Headers({ a: '1' }); globalThis.t = new Headers({ a: '2' }); let n = 0; for (let i = 0; i < 20; i++) n += h.has('a'); n === 20 ? 'ok' : 'no'");
    // One, as a loop over a new list asks it, and two by turns.
    for ([_][]const u8{
        "n = 0; for (let i = 0; i < 2000; i++) n += h.has('a') + (h.get('a') === '1'); n === 4000 ? 'ok' : 'no'",
        "n = 0; for (let i = 0; i < 2000; i++) n += (h.get('a') === '1') + (t.get('a') === '2'); n === 4000 ? 'ok' : 'no'",
    }) |loop| {
        const reads = try counter("young_name_reads");
        const anchors = try anchorsGiven();
        try ok(page.realm, loop);
        const by_name = try counter("young_name_reads") - reads;
        errdefer std.debug.print("{d} of 4000 calls looked their object up by its name\n", .{by_name});
        try testing.expect(by_name <= 8);
        // (The one of the two that the first loop left without.)
        try testing.expectEqual(anchors + 1, try anchorsGiven());
    }
    // Eight by turns: each has its anchor in the end.
    const before = try anchorsGiven();
    try ok(page.realm, "globalThis.many = Array.from({ length: 8 }, (_, i) => new Headers({ a: String(i) })); n = 0; for (let i = 0; i < 8000; i++) n += many[i % 8].get('a') === String(i % 8); n === 8000 ? 'ok' : 'no'");
    const given = try anchorsGiven() - before;
    errdefer std.debug.print("{d} anchors for eight objects\n", .{given});
    try testing.expect(given >= 8 and given <= 10);
    // What has moved in a collection, and what was made in its place, are asked anew.
    try young(&page);
    try ok(page.realm, "h.append('b', '2'); t = null; const next = Array.from({ length: 64 }, (_, i) => new Headers({ a: 'n' + i })); [...h].length === 2 && h.get('a') === '1' && next.every((o, i) => o.get('a') === 'n' + i) ? 'ok' : 'no'");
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

/// One agent on a thread of its own: a page that is navigated again and again, its frames, which come and go, and objects that one realm
/// has of another. No realm has a document, and nothing is of another agent's.
const Agent = struct {
    allocator: std.mem.Allocator,
    seed: u64,
    rounds: u32,
    /// Whether the page has an isolated world: none, one that comes halfway, while objects are young, or one from the start.
    worlds: enum { none, halfway, always } = .none,
    failure: ?anyerror = null,
    /// How often each of these came about.
    seen: struct { frames: u32 = 0, detached: u32 = 0, ended: u32 = 0, navigations: u32 = 0, shared: u32 = 0, worlds: u32 = 0, crossed: u32 = 0 } = .{},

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

    /// `source`'s answer in `realm`. OWNED.
    fn answerOf(self: *Agent, realm: runtime.Context, source: []const u8) ![]u8 {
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
        if (said.count == 0) return answer;
        self.allocator.free(answer);
        return error.ScriptThrew;
    }

    fn eval(self: *Agent, realm: runtime.Context, source: []const u8) !void {
        const answer = try self.answerOf(realm, source);
        defer self.allocator.free(answer);
        if (std.mem.eql(u8, "ok", answer)) return;
        std.debug.print("seed {d}: {s}\n", .{ self.seed, answer });
        return error.WrongAnswer;
    }

    /// The realms of the agent's one tab as they are now.
    const Tab = struct {
        owner: *Agent,
        agent: *engine.Agent,
        scope: *runtime.BrowserScope,
        page: runtime.Context,
        frames: [3]?runtime.Context = @splat(null),
        /// Which frame an object of a frame is said to be from: never the same twice.
        frame_ids: [3]u32 = @splat(0),
        world: ?runtime.Context = null,

        fn open(owner: *Agent, agent: *engine.Agent, scope: *runtime.BrowserScope) !Tab {
            var tab: Tab = .{ .owner = owner, .agent = agent, .scope = scope, .page = undefined };
            tab.page = try tab.windowRealm(null, .new_window_proxy);
            errdefer tab.close();
            try owner.eval(tab.page, the_walk);
            return tab;
        }

        /// The page's end is that of all that ever was in the tab.
        fn close(tab: *Tab) void {
            engine.destroyWindowRealm(tab.page, .global_detached);
        }

        fn windowRealm(tab: *Tab, parent: ?runtime.Context, global_this: engine.GlobalThis) !runtime.Context {
            return engine.createWindowRealm(&.{
                .agent_cluster_cross_origin_isolated = true,
                .agent = tab.agent,
                .allocator = tab.owner.allocator,
                .from_snapshot = false,
                .timer = null,
                .origin = "https://walk.test",
                .browser_scope = tab.scope,
                .parent = parent,
                .create_global_object = Host.window,
                .host = tab.owner,
                .global_this = global_this,
            });
        }

        /// One of the realms that a script may run in.
        fn any(tab: *const Tab, random: std.Random) runtime.Context {
            const which = random.uintLessThan(usize, tab.frames.len + 3);
            if (which < tab.frames.len) if (tab.frames[which]) |frame| return frame;
            if (which == tab.frames.len) if (tab.world) |world| return world;
            return tab.page;
        }

        /// A frame comes, or one goes: with what script holds of it still, or whole, at once.
        fn changeFrames(tab: *Tab, random: std.Random) !void {
            const at = random.uintLessThan(usize, tab.frames.len);
            const seen = &tab.owner.seen;
            const gone = tab.frames[at] orelse {
                const made = try tab.windowRealm(tab.page, .new_window_proxy);
                tab.frames[at] = made;
                seen.frames += 1;
                tab.frame_ids[at] = seen.frames;
                // (No listener is called in a frame that has no document.)
                try tab.owner.eval(made, "globalThis.silent = true; 'ok'");
                return tab.owner.eval(made, the_walk);
            };
            tab.frames[at] = null;
            if (random.boolean()) {
                seen.detached += 1;
                return engine.destroyWindowRealm(gone, .navigable_destroyed);
            }
            seen.ended += 1;
            engine.destroyWindowRealm(gone, .global_detached);
            var source: [32]u8 = undefined;
            try tab.owner.eval(tab.page, try std.fmt.bufPrint(&source, "gone({d})", .{tab.frame_ids[at]}));
        }

        const Given = struct {
            value: *ffi.Value,
            kind_and_number: []u8,

            fn release(given: Given, owner: *Agent) void {
                ffi.v8_Global_Dispose(given.value);
                owner.allocator.free(given.kind_and_number);
            }
        };

        /// One object of `from`'s, or null where the walk has none to give: one that native code can hand on for `native`. The caller's to
        /// release.
        fn give(tab: *Tab, from: runtime.Context, random: std.Random, native: bool) !?Given {
            var source: [48]u8 = undefined;
            const what = try tab.owner.answerOf(from, try std.fmt.bufPrint(&source, "give({d}, {})", .{ random.int(u31), native }));
            errdefer tab.owner.allocator.free(what);
            if (std.mem.eql(u8, what, "none")) {
                tab.owner.allocator.free(what);
                return null;
            }
            const given: Given = .{ .value = try page_mod.global(from, "given"), .kind_and_number = what };
            errdefer ffi.v8_Global_Dispose(given.value);
            try page_mod.dropGlobal(from, "given");
            return given;
        }

        /// `to` keeps `given` (BORROWED), an object of the frame `id`, or 0 for one of the page.
        fn take(tab: *Tab, to: runtime.Context, given: Given, id: u32) !void {
            try page_mod.setGlobal(to, "given", given.value);
            var source: [96]u8 = undefined;
            try tab.owner.eval(to, try std.fmt.bufPrint(&source, "take({s}, {d})", .{ given.kind_and_number, id }));
            tab.owner.seen.shared += 1;
        }

        /// The page gets an object of a frame, or a frame one of the page.
        fn share(tab: *Tab, random: std.Random) !void {
            const at = random.uintLessThan(usize, tab.frames.len);
            const its = tab.frames[at] orelse return;
            const inwards = random.boolean();
            const given = (try tab.give(if (inwards) tab.page else its, random, false)) orelse return;
            defer given.release(tab.owner);
            try tab.take(if (inwards) its else tab.page, given, if (inwards) 0 else tab.frame_ids[at]);
        }

        /// The world's script gets an object of the page's, or the page's one of the world's, as a member of the platform hands it one: a
        /// wrapper of its own, which is tied to the one that the other has.
        fn cross(tab: *Tab, world: runtime.Context, random: std.Random) !void {
            const inwards = random.boolean();
            const from, const to = if (inwards) .{ tab.page, world } else .{ world, tab.page };
            const given = (try tab.give(from, random, true)) orelse return;
            defer given.release(tab.owner);
            try giveTo(to, "given", engine.convertToPlatformObject(from, runtime.JSValue.fromHandle(@ptrCast(given.value))) orelse return error.NoPlatformObject);
            var source: [96]u8 = undefined;
            try tab.owner.eval(to, try std.fmt.bufPrint(&source, "take({s}, 0, true)", .{given.kind_and_number}));
            tab.owner.seen.crossed += 1;
        }

        /// A new page has the tab, and maybe an object of the old one, which lives for as long as that is held. Its frames go with it.
        fn navigate(tab: *Tab, random: std.Random) !void {
            const old = tab.page;
            // (Before the new page has the global that a script finds the old one's names on.)
            const given = if (random.boolean()) try tab.give(old, random, false) else null;
            defer if (given) |one| one.release(tab.owner);
            tab.page = try tab.windowRealm(null, .{ .window_proxy_of = old });
            defer engine.destroyWindowRealm(old, .global_detached);
            tab.frames = @splat(null);
            tab.world = null;
            tab.owner.seen.navigations += 1;
            try tab.owner.eval(tab.page, the_walk);
            if (given) |one| try tab.take(tab.page, one, 0);
        }

        fn makeWorld(tab: *Tab) !void {
            if (tab.world != null) return;
            tab.world = try engine.createWorldRealm(tab.page, &.{ .world = 1, .name = "the walk's" });
            tab.owner.seen.worlds += 1;
            try tab.owner.eval(tab.world.?, the_walk);
        }
    };

    fn steps(self: *Agent) !void {
        var scope = runtime.BrowserScope.init(self.allocator);
        defer scope.deinit();
        var queue = DeferredTeardown.init(self.allocator);
        defer queue.deinit();
        const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .deferred_teardown = &queue, .allocator = self.allocator });
        defer engine.destroyAgent(agent);
        const isolate: *ffi.Isolate = @ptrCast(@alignCast(agent));
        var tab = try Tab.open(self, agent, &scope);
        defer tab.close();
        var generator = std.Random.DefaultPrng.init(self.seed);
        const random = generator.random();
        for (0..self.rounds) |round| {
            errdefer std.debug.print("seed {d}, round {d}\n", .{ self.seed, round });
            var source: [64]u8 = undefined;
            if (self.worlds == .always or self.worlds == .halfway and round > self.rounds / 2) try tab.makeWorld();
            try self.eval(tab.any(random), try std.fmt.bufPrint(&source, "walk({d}, 160)", .{random.int(u31)}));
            switch (random.uintLessThan(u8, 16)) {
                0...3 => try tab.changeFrames(random),
                4...7 => try tab.share(random),
                8 => try tab.navigate(random),
                else => if (tab.world) |world| try tab.cross(world, random),
            }
            switch (random.uintLessThan(u8, 10)) {
                0...4 => ffi.v8_test_Isolate_MinorGC(isolate, random.intRangeAtMost(u32, 1, 3)),
                5 => ffi.v8_test_Isolate_CollectWithoutDrain(isolate),
                6 => _ = ffi.v8_test_Isolate_StartIncrementalMarking(isolate),
                else => {},
            }
            if (random.boolean()) _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
            if (random.boolean()) _ = queue.runSlice(DeferredTeardown.slice_budget);
        }
        // The last ones' objects are young when their realms end.
    }

    /// `walk(seed, steps)`: a page's worth of objects of a dozen kinds, each with what is to be true of it. `give` has one of them ready for
    /// another realm as `given`, which that one's `take` keeps; `gone` lets go of those of a frame that has ended, which answer nothing.
    const the_walk =
        \\(() => {
        \\  const same = (a, b, what) => { if (!Object.is(a, b)) throw new Error(`${what}: ${String(a)} is not ${String(b)}`); };
        \\  const reads = (type, name) => { const get = Object.getOwnPropertyDescriptor(type.prototype, name).get; return (o) => get.call(o); };
        \\  // (`put`: what a script has put on its own wrapper, which no other world's script finds on its.)
        \\  const kinds = [
        \\    { make: (n) => new Event('t' + n, { cancelable: n % 2 === 0 }), check: (o, n) => { same(o.type, 't' + n, 'type'); same(o.cancelable, n % 2 === 0, 'cancelable'); }, ask: reads(Event, 'type') },
        \\    { make: (n) => new CustomEvent('c' + n, { detail: { n } }), check: (o, n) => { same(o.type, 'c' + n, 'type'); same(o.detail.n, n, 'detail'); }, ask: reads(CustomEvent, 'detail') },
        \\    { make: (n) => { const f = new FormData(); f.append('n', String(n)); return f; }, check: (o, n) => same(o.get('n'), String(n), 'a form'), ask: (o) => FormData.prototype.get.call(o, 'n') },
        \\    { make: (n) => new Headers({ n: String(n) }), check: (o, n) => same(o.get('n'), String(n), 'headers'), ask: (o) => Headers.prototype.get.call(o, 'n') },
        \\    { make: (n) => new URLSearchParams('n=' + n), check: (o, n) => same(o.get('n'), String(n), 'params'), ask: (o) => URLSearchParams.prototype.get.call(o, 'n') },
        \\    { make: (n) => new URL('https://walk.test/?n=' + n), check: (o, n) => { same(o.searchParams, o.searchParams, 'searchParams'); same(o.searchParams.get('n'), String(n), 'a URL'); }, ask: reads(URL, 'href') },
        \\    { make: (n) => { const c = new AbortController(); if (n % 5 === 0) c.abort(n); return c; }, put: (o, n) => { if (n % 3 === 0) o.kept = o.signal; }, check: (o, n) => { same(o.signal.aborted, n % 5 === 0, 'aborted'); if (n % 5 === 0) same(o.signal.reason, n, 'reason'); if (n % 3 === 0) same(o.kept, o.signal, 'signal'); }, ask: reads(AbortController, 'signal') },
        \\    { make: (n) => { const d = new DataTransfer(); if (n % 3) d.items.add('n' + n, 'text/plain'); return d; }, put: (o, n) => { if (n % 2) o.kept = o.files; }, check: (o, n) => { same(o.getData('text'), n % 3 ? 'n' + n : '', 'a transfer'); same(o.items, o.items, 'items'); if (n % 2) same(o.kept, o.files, 'files'); }, ask: reads(DataTransfer, 'items') },
        \\    { make: (n) => new TextDecoder(n % 2 ? 'utf-8' : 'utf-16le'), check: (o, n) => same(o.encoding, n % 2 ? 'utf-8' : 'utf-16le', 'encoding'), ask: reads(TextDecoder, 'encoding') },
        \\    { make: (n) => new MouseEvent('m', { clientX: n }), check: (o, n) => same(o.clientX, n, 'clientX'), ask: reads(MouseEvent, 'clientX') },
        \\    // Its numbers are in the object: it answers as long as it is there, and native code has none to hand on.
        \\    { numbers: true, make: (n) => new DOMMatrix([n, 0, 0, 1, 0, n + 1]), check: (o, n) => { same(o.a, n, 'a'); same(o.f, n + 1, 'f'); } },
        \\    // These call what their own realm's script gave them, which is over with their frame: they stay where they are.
        \\    { stays: true, make: (n) => { const t = new EventTarget(); t.heard = 0; t.addEventListener('e', (e) => { t.heard += n; same(e.target, t, 'target'); }); return t; }, check: (o, n) => { const had = o.heard; o.dispatchEvent(new Event('e')); same(o.heard, globalThis.silent ? 0 : had + n, 'heard'); } },
        \\    { stays: true, make: (n) => class extends EventTarget { n = n; }, check: (o, n) => { const t = new o(); same(t.n, n, 'an heir'); t.dispatchEvent(new Event('x')); } },
        \\  ];
        \\  const slots = new Array(96).fill(null); const ages = new WeakMap();
        \\  let s = 0; const upTo = (n) => { s = (Math.imul(s, 1664525) + 1013904223) >>> 0; return (s >>> 8) % n; };
        \\  const check = (slot) => { slot.kind.check(slot.o, slot.n); same(ages.get(slot.o), slot.n, 'a WeakMap'); };
        \\  globalThis.walk = (seed, steps) => {
        \\    s = seed >>> 0;
        \\    for (let i = 0; i < steps; i++) {
        \\      const at = upTo(slots.length), slot = slots[at], n = upTo(100000);
        \\      switch (upTo(9)) {
        \\        case 0: case 1: case 2: { const kind = kinds[upTo(kinds.length)], o = kind.make(n); kind.put?.(o, n); slots[at] = { kind, n, o }; ages.set(o, n); break; }
        \\        case 3: slots[at] = null; break;
        \\        case 4: for (let j = upTo(12); j >= 0; j--) kinds[upTo(kinds.length)].make(j); break;
        \\        case 5: if (slot) check(slot); break;
        \\        case 6: if (slot && typeof slot.o === 'object') { slot.o['p' + upTo(4)] = slot; if (upTo(4) === 0) Object.setPrototypeOf(slot.o, Object.create(Object.getPrototypeOf(slot.o))); } break;
        \\        case 7: { let garbage = []; for (let j = upTo(400); j >= 0; j--) garbage.push({ j, a: [j] }); break; }
        \\        case 8: { const other = slots[upTo(slots.length)]; if (slot && other) slot.other = other; break; }
        \\      }
        \\    }
        \\    for (const slot of slots) if (slot) check(slot);
        \\    return 'ok';
        \\  };
        \\  globalThis.give = (seed, native) => {
        \\    s = seed >>> 0; const mine = slots.filter((slot) => slot && !slot.kind.stays && slot.from === undefined && !(native && slot.kind.numbers));
        \\    if (!mine.length) return 'none';
        \\    const slot = mine[upTo(mine.length)]; globalThis.given = slot.o; return kinds.indexOf(slot.kind) + ', ' + slot.n;
        \\  };
        \\  globalThis.take = (kind, n, from, crossed) => {
        \\    const slot = slots[(kind * 31 + n) % slots.length] = { kind: kinds[kind], n, o: given, from }; globalThis.given = undefined;
        \\    if (crossed) slot.kind.put?.(slot.o, n);
        \\    ages.set(slot.o, n); check(slot); return 'ok';
        \\  };
        \\  globalThis.gone = (from) => {
        \\    slots.forEach((slot, at) => {
        \\      if (!slot || slot.from !== from) return;
        \\      slots[at] = null; let answered = !!slot.kind.ask;
        \\      if (answered) try { slot.kind.ask(slot.o); } catch (e) { if (e.name !== 'TypeError') throw e; answered = false; }
        \\      if (answered) throw new Error(`an object of a frame that has ended answered: kind ${kinds.indexOf(slot.kind)}`);
        \\    });
        \\    return 'ok';
        \\  };
        \\  return 'ok';
        \\})()
    ;
};

test "node650: a walk of thousands of steps makes, keeps, drops and changes young objects through young and full collections, frames that come and go, navigations and an isolated world, in three agents at once" {
    test_process.start();
    interfaces.process_hooks.startHooksForTest();
    var allocators: [3]poisoning.DebugAllocator(.{}) = @splat(.init);
    var agents: [allocators.len]Agent = undefined;
    var threads: [allocators.len]std.Thread = undefined;
    const seed = testing.random_seed;
    errdefer std.debug.print("the test's seed: {d}\n", .{seed});
    for (&agents, &allocators, 0..) |*agent, *allocator, i| agent.* = .{ .allocator = allocator.allocator(), .seed = @as(u64, seed) +% i * 7919, .rounds = 80, .worlds = ([_]@TypeOf(agent.worlds){ .halfway, .always, .none })[i] };
    for (&threads, &agents) |*thread, *agent| thread.* = try std.Thread.spawn(.{ .stack_size = 16 * 1024 * 1024 }, Agent.run, .{agent});
    for (threads) |thread| thread.join();
    for (agents) |agent| if (agent.failure) |err| return err;
    try testing.expect(agents[1].seen.crossed > 0);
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

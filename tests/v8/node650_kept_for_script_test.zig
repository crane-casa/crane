//! What an object keeps for script is there when the object is, whatever collection came while it was made (GitHub #1777).
//!
//! Many objects of the platform keep something for script: an observer its callback, an event its detail, an event target its listeners, a
//! stream its source, a policy its functions, a range its nodes. A full collection finds all of that through the object's wrapper, and empties
//! what it does not find, whoever else has it. So each has to be named to the collector from the step that keeps it to the step where the
//! wrapper leads to the object, and every new way to a wrapper is a chance to leave one out: #1652, #1671 and #1777 were one each. A page
//! hears nothing of it. Its observer is never called again, or its event has lost its detail.
//!
//! So each kind is made here with a full collection, and with the start of V8's marking for one, at every place of its making where the adapter
//! asks V8 for memory (every_allocation.zig, `everyPlace`): in a page alone, in one that has an isolated world, as every page has that a
//! DevTools client drives, and in one whose objects are never young, as in a build with -Dv8-young-objects=false. Two of the kind are made before,
//! since the first two of a realm go other ways than all the others, and a whole collection comes before each one that is asked, so that its
//! making is the first since then: there the adapter makes an object of V8's for the young ones (young_objects.zig `Names.arm`), and an anchor
//! for one that is not young or is of a class of the page's, since no dead one has left any.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");
const every_allocation = @import("every_allocation.zig");
const settled_from_the_start = @import("settled_from_the_start.zig");
const Page = fixture.Page;

/// `make` gives what `call` is given, `call` makes the object that keeps it, and `right` says whether it still does. `heard()` is a function that
/// counts its calls, as `f`, with the count, `n`.
const Kind = struct {
    says: []const u8,
    make: []const u8 = "heard()",
    call: []const u8,
    right: []const u8,
    /// What it keeps shows in no read: none of the agent's holds may be emptied, all whose owners the test keeps.
    counted: bool = false,
};

const kinds = [_]Kind{
    // Observers, whose callback is kept in a hold of the agent's.
    .{ .says = "MutationObserver", .call = "new MutationObserver(made.f)", .right = "got instanceof MutationObserver", .counted = true },
    .{ .says = "IntersectionObserver", .call = "new IntersectionObserver(made.f)", .right = "got instanceof IntersectionObserver", .counted = true },
    .{ .says = "ResizeObserver", .call = "new ResizeObserver(made.f)", .right = "got instanceof ResizeObserver", .counted = true },
    .{ .says = "PerformanceObserver", .call = "new PerformanceObserver(made.f)", .right = "got instanceof PerformanceObserver", .counted = true },
    .{ .says = "ReportingObserver", .call = "new ReportingObserver(made.f)", .right = "got instanceof ReportingObserver", .counted = true },
    // The same of a class of the page's, and for another NewTarget: the generic callback links the object.
    .{ .says = "a class that extends MutationObserver", .call = "new (class extends MutationObserver {})(made.f)", .right = "got instanceof MutationObserver", .counted = true },
    .{ .says = "a class that extends IntersectionObserver", .call = "new (class extends IntersectionObserver {})(made.f)", .right = "got instanceof IntersectionObserver", .counted = true },
    .{ .says = "a class that extends ResizeObserver", .call = "new (class extends ResizeObserver {})(made.f)", .right = "got instanceof ResizeObserver", .counted = true },
    .{ .says = "a class that extends PerformanceObserver", .call = "new (class extends PerformanceObserver {})(made.f)", .right = "got instanceof PerformanceObserver", .counted = true },
    .{ .says = "a class that extends ReportingObserver", .call = "new (class extends ReportingObserver {})(made.f)", .right = "got instanceof ReportingObserver", .counted = true },
    .{ .says = "MutationObserver for another NewTarget", .call = "Reflect.construct(MutationObserver, [made.f], class {})", .right = "!(got instanceof MutationObserver) && MutationObserver.prototype.takeRecords.call(got).length === 0", .counted = true },
    .{ .says = "a class that extends CustomEvent", .call = "new (class extends CustomEvent {})('x', { detail: made })", .right = "got.detail === made" },
    .{ .says = "a class that extends EventTarget and hears", .call = "new (class extends EventTarget { constructor() { super(); this.addEventListener('x', made.f); } })()", .right = "(got.dispatchEvent(new Event('x')), made.n === 1)" },
    // Events, and what they were given.
    .{ .says = "CustomEvent.detail", .call = "new CustomEvent('x', { detail: made })", .right = "got.detail === made" },
    .{ .says = "initCustomEvent()", .call = "((e) => (e.initCustomEvent('x', false, false, made), e))(document.createEvent('CustomEvent'))", .right = "got.detail === made" },
    .{ .says = "MessageEvent.data", .call = "new MessageEvent('x', { data: made })", .right = "got.data === made" },
    .{ .says = "ErrorEvent.error", .call = "new ErrorEvent('x', { error: made })", .right = "got.error === made" },
    .{ .says = "PromiseRejectionEvent", .call = "new PromiseRejectionEvent('x', { promise: Promise.resolve(), reason: made })", .right = "got.reason === made && got.promise instanceof Promise" },
    .{ .says = "PopStateEvent.state", .call = "new PopStateEvent('x', { state: made })", .right = "got.state === made" },
    .{ .says = "MouseEvent.relatedTarget", .make = "document.createElement('i')", .call = "new MouseEvent('x', { relatedTarget: made })", .right = "got.relatedTarget === made" },
    .{ .says = "SubmitEvent.submitter", .make = "document.createElement('button')", .call = "new SubmitEvent('x', { submitter: made })", .right = "got.submitter === made" },
    // Listeners and handlers of an object that was just made.
    .{ .says = "EventTarget and a listener", .call = "((t) => (t.addEventListener('x', made.f), t))(new EventTarget())", .right = "(got.dispatchEvent(new Event('x')), made.n === 1)" },
    .{ .says = "EventTarget and a listener that is an object", .call = "((t) => (t.addEventListener('x', { handleEvent: made.f }), t))(new EventTarget())", .right = "(got.dispatchEvent(new Event('x')), made.n === 1)" },
    .{ .says = "XMLHttpRequest.onload", .call = "Object.assign(new XMLHttpRequest(), { onload: made.f })", .right = "got.onload === made.f && (got.dispatchEvent(new Event('load')), made.n === 1)" },
    .{ .says = "MessagePort.onmessage", .call = "Object.assign(new MessageChannel().port1, { onmessage: made.f })", .right = "got.onmessage === made.f && (got.dispatchEvent(new Event('message')), made.n === 1)" },
    .{ .says = "Element.onclick", .call = "Object.assign(document.createElement('i'), { onclick: made.f })", .right = "got.onclick === made.f && (got.click(), made.n === 1)" },
    .{ .says = "Image.onload", .call = "Object.assign(new Image(), { onload: made.f })", .right = "got.onload === made.f && (got.dispatchEvent(new Event('load')), made.n === 1)" },
    // A signal, its reason and its listeners.
    .{ .says = "AbortSignal.abort()", .call = "AbortSignal.abort(made)", .right = "got.reason === made" },
    .{ .says = "AbortController.abort()", .call = "((c) => (c.abort(made), c))(new AbortController())", .right = "got.signal.reason === made" },
    .{ .says = "AbortSignal.any()", .make = "((c) => (c.abort(c), c))(new AbortController())", .call = "AbortSignal.any([made.signal])", .right = "got.reason === made" },
    .{ .says = "AbortSignal and a listener", .call = "((c) => (c.signal.addEventListener('abort', made.f), c))(new AbortController())", .right = "(got.abort(), made.n === 1)" },
    .{ .says = "a Request's signal", .make = "new AbortController()", .call = "new Request('https://evt657.test/', { signal: made.signal })", .right = "(made.abort(got), got.signal.reason === got)" },
    // Iterators and walkers.
    .{ .says = "NodeIterator and its filter", .make = "((h) => ({ h, root: document.createElement('p') }))(heard())", .call = "document.createNodeIterator(made.root, NodeFilter.SHOW_ALL, made.h.f)", .right = "got.root === made.root && got.filter === made.h.f && (got.nextNode(), made.h.n === 1)" },
    .{ .says = "TreeWalker and its filter", .make = "((p) => (p.append(document.createElement('b')), { p, filter: { acceptNode: () => NodeFilter.FILTER_ACCEPT } }))(document.createElement('p'))", .call = "document.createTreeWalker(made.p, NodeFilter.SHOW_ALL, made.filter)", .right = "got.root === made.p && got.filter === made.filter && got.firstChild() === made.p.firstChild" },
    .{ .says = "URLSearchParams.entries()", .make = "new URLSearchParams('a=1&b=2')", .call = "made.entries()", .right = "String([...got]) === 'a,1,b,2'" },
    .{ .says = "Headers.keys()", .make = "new Headers({ a: '1', b: '2' })", .call = "made.keys()", .right = "String([...got]) === 'a,b'" },
    .{ .says = "FormData.values()", .make = "((d) => (d.append('a', '1'), d))(new FormData())", .call = "made.values()", .right = "String([...got]) === '1'" },
    .{ .says = "ReadableStream.values()", .make = "new ReadableStream()", .call = "made.values()", .right = "made.locked && typeof got.next === 'function'" },
    // Streams, what they call and the promises that they settle.
    .{ .says = "ReadableStream and its source", .call = "new ReadableStream({ cancel: (why) => { made.why = why; } })", .right = "(got.cancel(made), made.why === made)", .counted = true },
    .{ .says = "ReadableStream and its size()", .call = "new ReadableStream({ start: (c) => { made.c = c; } }, { highWaterMark: 5, size: () => ++made.n })", .right = "(made.c.enqueue('x'), made.n === 1)", .counted = true },
    .{ .says = "WritableStream and its sink", .call = "new WritableStream({ write: made.f })", .right = "got instanceof WritableStream", .counted = true },
    .{ .says = "TransformStream", .call = "new TransformStream({ transform: made.f })", .right = "got.readable instanceof ReadableStream && got.writable instanceof WritableStream", .counted = true },
    .{ .says = "ReadableStreamDefaultReader.closed", .make = "((s) => ({ s, c: s.c }))(((o) => (o.s = new ReadableStream({ start: (c) => { o.c = c; } }), o))({}))", .call = "made.s.s.getReader()", .right = "got.closed instanceof Promise && got.closed === got.closed", .counted = true },
    .{ .says = "customElements.whenDefined()", .make = "'z-' + serial++", .call = "customElements.whenDefined(made)", .right = "got instanceof Promise && (customElements.define(made, class extends HTMLElement {}), waits.push([made, got]), true)" },
    // Functions that the page gave for later.
    .{ .says = "trustedTypes.createPolicy()", .call = "trustedTypes.createPolicy('p' + serial++, { createHTML: (text) => (made.f(), text + '!') })", .right = "String(got.createHTML('x')) === 'x!' && made.n === 1" },
    // Nodes that only the object leads to.
    .{ .says = "StaticRange", .make = "document.createElement('i')", .call = "new StaticRange({ startContainer: made, startOffset: 0, endContainer: made, endOffset: 0 })", .right = "got.startContainer === made && got.endContainer === made" },
    .{ .says = "Range", .make = "document.createElement('i')", .call = "((r) => (r.selectNodeContents(made), r))(new Range())", .right = "got.startContainer === made" },
    .{ .says = "querySelectorAll()", .make = "((p) => (p.append(document.createElement('b')), p))(document.createElement('p'))", .call = "made.querySelectorAll('b')", .right = "((b) => (made.textContent = '', got.length === 1 && got[0] === b))(made.firstChild)" },
    .{ .says = "MutationRecord", .make = "document.createElement('p')", .call = "((o) => (o.observe(made, { childList: true }), made.append('t'), o.takeRecords()))(new MutationObserver(() => {}))", .right = "got.length === 1 && got[0].target === made && got[0].addedNodes[0] === made.firstChild" },
    // A value that the object has a copy of.
    .{ .says = "PerformanceMark.detail", .call = "performance.mark('m', { detail: { is: [1, 2] } })", .right = "String(got.detail.is) === '1,2'" },
    .{ .says = "Response.body", .make = "new ReadableStream()", .call = "new Response(made)", .right = "got.body === made" },
};

const ways = [_][]const u8{ "full: true", "marks: true" };

fn threw(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("reported: {s}\n", .{info.message});
}

/// `young`: a new object of the page's has no anchor yet.
fn keepsWhatItWasGiven(page: *Page, young: bool) !void {
    try every_allocation.install(page.realm);
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    try fixture.ok(page.realm,
        \\globalThis.heard = () => { const it = { n: 0 }; it.f = () => { it.n++; return NodeFilter.FILTER_ACCEPT; }; return it; };
        // Each stays, so that nothing is taken because its owner is gone.
        \\globalThis.kept = []; globalThis.waits = []; globalThis.serial = 0;
        // A whole collection, before each look: what V8 has begun to mark for ends in it. (It comes with a String that was never asked for before.)
        \\globalThis.whole = () => { collectAt(1, true); btoa('text ' + serial++); if (collectAt(0, false) !== 0) throw new Error('nothing came'); return true; };
        \\'ok'
    );
    var lost: usize = 0;
    for (kinds) |kind| for (ways) |way| {
        ffi.v8_Isolate_RequestGarbageCollection(isolate);
        var emptied: u64 = 0;
        ffi.v8_test_TracedHolds_Stats(isolate, null, null, &emptied);
        // (Of the young ones the first since a collection has a place, which is this one where `make` makes no object of the platform.)
        const least: u32 = if (!young or std.mem.eql(u8, kind.make, "heard()")) 1 else 0;
        var buffer: [2048]u8 = undefined;
        const source = try std.fmt.bufPrint(&buffer,
            \\((kind) => {{ for (let i = 0; i < 2; i++) kind.call(kind.make()); whole(); return everyPlace(kind); }})({{
            \\  {s}, make: () => ({s}), call: (made) => {{ const got = {s}; kept.push(made, got); return got; }}, right: (made, got) => whole() && ({s}), least: {d},
            \\}})
        , .{ way, kind.make, kind.call, kind.right, least });
        const said = engine.evaluateClassicScriptToString(page.realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = threw, .host = null }) catch try testing.allocator.dupe(u8, "it threw");
        defer testing.allocator.free(said);
        var now: u64 = 0;
        ffi.v8_test_TracedHolds_Stats(isolate, null, null, &now);
        const wrong = !std.mem.eql(u8, said, "ok");
        const gone = kind.counted and now != emptied;
        if (wrong or gone) {
            lost += 1;
            std.debug.print("{s}, {s}: {s}; {d} holds were emptied\n", .{ kind.says, way, said, now - emptied });
        }
    };
    try testing.expectEqual(0, lost);
    // Whoever waits for a name hears of it, in the microtasks behind this script.
    try fixture.ok(page.realm, "globalThis.told = 0; for (const [name, promise] of waits) promise.then((made) => { if (made === customElements.get(name)) told++; }); 'ok'");
    try fixture.ok(page.realm, "waits.length > 0 && told === waits.length ? 'ok' : told + ' of ' + waits.length + ' promises were kept'");
}

test "node650 kept for script: what an object keeps is there, whatever collection comes while the object is made" {
    var page = try Page.make();
    defer page.end();
    try keepsWhatItWasGiven(&page, v8.young_objects.enabled);
}

test "node650 kept for script: what an object keeps is there in a page that has an isolated world" {
    var page = try Page.make();
    defer page.end();
    _ = try page.world(1);
    try keepsWhatItWasGiven(&page, v8.young_objects.enabled);
}

test "node650 kept for script: what an object keeps is there in a page whose objects are never young" {
    var page = try Page.make();
    defer page.end();
    settled_from_the_start.from(page.realm);
    try keepsWhatItWasGiven(&page, false);
}

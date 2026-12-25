//! The storage of a realm's dead events and observers is its next ones' (GitHub #650; runtime.DeadObjects).
//!
//! A page that handles a message makes an event for it and drops it. The event holds nothing when it dies, and still its two
//! blocks went back to the heap and two like them were asked for: 365 of the 3,600 instructions of `new Event('x')` with the
//! event's death. What this file pins, beside tests/runtime/node650_dead_storage_test.zig and
//! tests/html/node650_reused_elements_test.zig, which pin the same of a document's elements:
//! - it engages: a page that goes on making and dropping events asks the heap for few;
//! - the storage goes to an object of the same interface of the same realm and to nothing else;
//! - an event made in it is one as any other, whatever was done to the dead one;
//! - it is free memory, and no object in any count;
//! - it goes: at the next safe point if the page made many other objects since and none of it, whatever died there (GitHub #1360); at
//!   the one after a collection that found no object of these kinds; when the event loop is idle, at a critical memory-pressure
//!   event, and with the realm.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;
const html = @import("html");
const platform = @import("platform");
const give_up = @import("give_up");
const memory_release = h.browser_mod.memory_release;

/// Objects a round makes and drops.
const round_size = 5000;

fn round(comptime made: []const u8) []const u8 {
    return "(function () { for (let i = 0; i < 5000; i++) { " ++ made ++ "; } })();";
}

const event = "new Event('x')";

/// The page goes on, and makes no event. How many wait then, at most: the observers' own.
const other_objects = "(function () { for (let i = 0; i < 1000; i++) new MutationObserver(() => {}); })(); TestUtils.gc();";
const other_objects_most = 1000 + 100;

/// Several of them, for objects of the engine's own, and then a safe point: the loop calls nothing of the browser's.
const young_collections = "globalThis.last = []; (function () { for (let i = 0; i < 3000000; i++) last = [last.length, i]; })(); document.createElement('i');";

fn scopeOf(page: h.Page) !*runtime.BrowserScope {
    return runtime.BrowserScope.ofInstance((try page.node("document")).instance());
}

/// The heap's pairs a script asked for.
fn askedOf(scope: *runtime.BrowserScope, page: h.Page, source: []const u8) !usize {
    const before = scope.slab.stats().total_allocated;
    try page.run(source);
    return scope.slab.stats().total_allocated - before;
}

/// The objects of the first round nobody counted; the second's stay.
fn twice(page: h.Page, comptime made: []const u8) !void {
    for (0..2) |_| {
        try page.run(round(made));
        try page.run("TestUtils.gc();");
    }
}

/// How many of a realm's dead objects are never issued again, being the newest: of the smallest of its interfaces.
fn neverIssued(objects: *const runtime.DeadObjects.Agent) usize {
    var most: usize = 0;
    var at = objects.first;
    while (at) |one| : (at = one.next) {
        for (one.kinds) |made| if (made) |kind| {
            most = @max(most, kind.storage.leastAge());
        };
    }
    return most;
}

/// Whether the last safe point put what waits for a realm's next objects of some interface into the order of its addresses, which one in
/// eight does where most of them lie apart (dead_storage.zig, "SIDE BY SIDE").
fn putInOrder(objects: *const runtime.DeadObjects.Agent) bool {
    var at = objects.first;
    while (at) |one| : (at = one.next) {
        for (one.kinds) |made| if (made) |kind| if (kind.storage.since_ordered == 0) return true;
    }
    return false;
}

fn engagesFor(comptime made: []const u8) !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = try scopeOf(page);
    try testing.expect(try askedOf(scope, page, round(made)) >= round_size);
    try twice(page, made);
    const objects = try objectsOf(page);
    const newest = neverIssued(objects);
    try testing.expect(newest >= 512);
    var ordered = [_]bool{ false, putInOrder(objects) };
    for (0..12) |turn| {
        const asked = try askedOf(scope, page, round(made));
        // All but the newest were written into dead ones: a run of them at a time, and a few of the last round's live. From the next
        // round on those are the first to be old enough, and the heap is asked for none. But the newest that waited beside others which
        // were put in order go back to the heap at the next safe point, and the round after that asks for as many again.
        const of_the_heap = turn == 0 or ordered[0];
        errdefer std.debug.print("{s}, round {d}: {d} asked of the heap, the newest {d} may not be issued; put in order at the last safe points: {any}\n", .{ made, turn, asked, newest, ordered });
        // (They go in runs of 16, and what filled none waited with the newest.)
        try testing.expect(if (of_the_heap) asked + 100 >= newest and asked <= newest + 100 else asked <= 100);
        try page.run("TestUtils.gc();");
        ordered = .{ ordered[1], putInOrder(objects) };
    }
}

fn engagesForEvents() !void {
    try engagesFor(event);
}

/// One script that goes on through several young collections, two kinds in turn.
fn engagesInOneScript() !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = try scopeOf(page);
    const aborts = "(function () { for (let i = 0; i < 30000; i++) new AbortController().abort(); })();";
    _ = try askedOf(scope, page, aborts);
    const asked = try askedOf(scope, page, aborts);
    // Of 60,000 objects. (Those that are made between a collection and the end of its dead are the heap's.)
    errdefer std.debug.print("{d} of 60,000 asked of the heap\n", .{asked});
    try testing.expect(asked <= 15_000);
}

test "node650: a script that makes and drops two kinds of objects through many collections asks the heap for few" {
    try h.onFreshThread(engagesInOneScript);
}

fn engagesForCustomEvents() !void {
    try engagesFor("new CustomEvent('x', { detail: i })");
}

fn engagesForMutationObservers() !void {
    try engagesFor("new MutationObserver(() => {})");
}

fn engagesForResizeObservers() !void {
    try engagesFor("new ResizeObserver(() => {})");
}

test "node650: past the second collection a page that makes and drops events asks the heap for few" {
    try h.onFreshThread(engagesForEvents);
}

test "node650: past the second collection a page that makes and drops custom events asks the heap for few" {
    try h.onFreshThread(engagesForCustomEvents);
}

test "node650: past the second collection a page that makes and drops mutation observers asks the heap for few" {
    try h.onFreshThread(engagesForMutationObservers);
}

test "node650: past the second collection a page that makes and drops resize observers asks the heap for few" {
    try h.onFreshThread(engagesForResizeObservers);
}

/// What a page makes to ask something once and drops, and the events that it makes itself: of each, a row of its own gained in
/// instructions and in cycles.
const others = [_][]const u8{
    "new EventTarget()",
    "new TextDecoder()",
    "new FormData()",
    "new FileReader()",
    "new DataTransfer()",
    "new DOMMatrix()",
    "new Path2D()",
    "new PerformanceObserver(() => {})",
    "new ByteLengthQueuingStrategy({ highWaterMark: 1 })",
    "new StaticRange({ startContainer: document.body, startOffset: 0, endContainer: document.body, endOffset: 0 })",
    "new UIEvent('x')",
    "new FocusEvent('x')",
    "new MouseEvent('x')",
    "new PointerEvent('x')",
    "new WheelEvent('x')",
    "new KeyboardEvent('x')",
    "new InputEvent('x')",
    "new CompositionEvent('x')",
    "new ProgressEvent('x')",
    "new DOMException('m', 'AbortError')",
    // One that the browser makes, for a call that failed.
    "try { document.createElement('1'); } catch {}",
};

fn engagesForTheOthers() !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = try scopeOf(page);
    var wrong: usize = 0;
    inline for (others) |made| {
        try twice(page, made);
        const asked = try askedOf(scope, page, round(made));
        const newest = neverIssued(try objectsOf(page));
        if (asked > newest + 100) {
            std.debug.print("{s}: {d} asked of the heap, the newest {d} may not be issued\n", .{ made, asked, newest });
            wrong += 1;
        }
        try page.run("TestUtils.gc();");
    }
    try testing.expectEqual(0, wrong);
}

test "node650: past the second collection a page that makes and drops any other small object asks the heap for few" {
    try h.onFreshThread(engagesForTheOthers);
}

fn staysInItsKind() !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = try scopeOf(page);
    try page.run("globalThis.frame = document.body.appendChild(document.createElement('iframe')); if (!frame.contentWindow.Event || frame.contentWindow.Event === Event) throw new Error('no realm of its own');");
    try twice(page, event);
    // Another interface, and the same one in another realm: they are the heap's.
    try testing.expect(try askedOf(scope, page, round("new CustomEvent('x')")) >= round_size);
    try testing.expect(try askedOf(scope, page, "(function () { const E = frame.contentWindow.Event; for (let i = 0; i < 5000; i++) new E('x'); })();") >= round_size);
    try testing.expect(try askedOf(scope, page, round("new MouseEvent('x')")) >= round_size);
    try testing.expect(try askedOf(scope, page, round(event)) <= 1400);
}

test "node650: a dead event's storage goes to its own interface in its own realm alone" {
    try h.onFreshThread(staysInItsKind);
}

fn isWhole() !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = try scopeOf(page);
    // What dies had been anything but new: a dispatched event's flags and path go the long way, a property and a prototype of its own.
    try page.run(
        \\globalThis.use = function (e, i) {
        \\  e.n = i; e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation(); e.returnValue = false; e.cancelBubble = true;
        \\  return e;
        \\};
        \\(function () { for (let i = 0; i < 5000; i++) { const e = new Event('was', { bubbles: true, cancelable: true, composed: true }); if (i % 3 === 0) use(e, i); if (i % 7 === 0) document.body.dispatchEvent(e); if (i % 11 === 0) e.initEvent('again', true, true); } })();
        \\TestUtils.gc();
        \\(function () { for (let i = 0; i < 5000; i++) { const e = new Event('was', { bubbles: true, cancelable: true, composed: true }); if (i % 3 === 0) use(e, i); if (i % 7 === 0) document.body.dispatchEvent(e); if (i % 11 === 0) e.initEvent('again', true, true); } })();
        \\TestUtils.gc();
    );
    const before = scope.slab.stats().total_allocated;
    const said = try h.engine.evaluateClassicScriptToString(page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 =
        \\(function () {
        \\  const wrong = [], all = [];
        \\  let last = 0;
        \\  for (let i = 0; i < 3000; i++) {
        \\    const e = new Event('is');
        \\    if (e.type !== 'is' || e.bubbles || e.cancelable || e.composed || e.defaultPrevented || e.cancelBubble || !e.returnValue || e.target || e.currentTarget || e.srcElement || e.eventPhase || e.isTrusted || e.n || e.composedPath().length || !(e.timeStamp >= last)) wrong.push(i);
        \\    last = e.timeStamp;
        \\    all.push(e);
        \\  }
        \\  if (new Set(all).size !== 3000) wrong.push('not each its own');
        \\  let heard = 0;
        \\  const hear = (e) => { if (e.type === 'is' && e.target === document.body && e.eventPhase === 2) heard += 1; };
        \\  document.body.addEventListener('is', hear);
        \\  for (const e of all) document.body.dispatchEvent(e);
        \\  document.body.removeEventListener('is', hear);
        \\  if (heard !== 3000) wrong.push('heard ' + heard);
        \\  return wrong.length ? wrong.slice(0, 5).join() : 'ok';
        \\})()
    }, "", null, testing.allocator, .{ .report = ignore });
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("ok", said);
    try testing.expect(scope.slab.stats().total_allocated - before <= 1400);
}

fn ignore(_: ?*anyopaque, _: *const h.engine.ErrorInfo) void {}

test "node650: an event made in a dead one's storage is a new event, whatever the dead one was" {
    try h.onFreshThread(isWhole);
}

fn objectsOf(page: h.Page) !*runtime.DeadObjects.Agent {
    const agent = page.browser.event_loop orelse return error.NoEventLoop;
    return &(agent.deferred_teardown orelse return error.NoQueue).dead_objects;
}

fn isFreeMemory() !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = try scopeOf(page);
    const objects = try objectsOf(page);
    try twice(page, event);
    try testing.expect(objects.resting() >= round_size - 100 and objects.resting() <= round_size + 100);
    const live = scope.slab.stats().currently_allocated;
    try page.run(round(event));
    try testing.expect(scope.slab.stats().currently_allocated >= live + round_size - 100);
    try page.run("TestUtils.gc();");
    try testing.expect(objects.resting() >= round_size - 100);
    try testing.expect(scope.slab.stats().currently_allocated <= live + 200);
}

test "node650: an event's storage that waits is no object in any count" {
    try h.onFreshThread(isFreeMemory);
}

fn goes() !void {
    const page = try h.Page.open();
    defer page.close();
    const objects = try objectsOf(page);
    const loop = page.browser.event_loop orelse return error.NoEventLoop;
    var hold: memory_release.HoldOff = .{};
    // A release of memory is held off throughout: the storage does not wait for one.
    hold.not_before_ns.store(std.math.maxInt(i64) / 2, .release);
    const gate: memory_release.Gate = .{ .hold = &hold };
    // (A critical notice starts one all the same, on a thread that writes into the record when it is done.)
    defer gate.settle();
    loop.memory_gate = gate;

    // Safe points that end a few dead events are in the middle of what the page makes, and what waits stays. The next one after the page
    // made many other objects, and no event.
    try twice(page, event);
    try testing.expect(objects.resting() >= round_size - 100);
    for (0..2) |_| {
        try page.run("for (let i = 0; i < 10; i++) new Event('x'); TestUtils.gc();");
        try testing.expect(objects.resting() >= round_size - 100);
    }
    try page.run(other_objects);
    try testing.expect(objects.resting() <= other_objects_most);

    // The safe point after the next collection, a full one or a young one, that finds no dead object of these kinds, though the
    // last one's may have ended a slice at a time, after the safe point that followed it.
    try twice(page, event);
    try testing.expect(objects.resting() >= round_size - 100);
    try page.run("TestUtils.gc();");
    try testing.expectEqual(@as(usize, 0), objects.resting());
    try twice(page, event);
    try testing.expect(objects.resting() >= round_size - 100);
    try page.run(young_collections);
    try testing.expectEqual(@as(usize, 0), objects.resting());
    // One safe point after several collections, of which the first alone found some: they wait like any other's. How many of
    // them end there is a matter of time; some do. The young generation is empty when the round begins: where the collections
    // before it left that nearly full, the first came near the round's end, and the few events after it were too few to leave
    // anything (DeadObjectStorage.open).
    try page.run("TestUtils.gc();");
    try page.run(comptime round(event) ++ young_collections);
    try testing.expect(objects.resting() != 0);
    try page.run(young_collections);
    try testing.expectEqual(@as(usize, 0), objects.resting());

    // An idle event loop. What was made before it leaves none after it either, whenever a collection finds it dead.
    try twice(page, event);
    try testing.expect(objects.resting() >= round_size - 100);
    try page.run(round(event));
    const deadline: give_up.Deadline = .default();
    while (objects.resting() != 0) {
        deadline.check("the idle loop to give the storage back") catch return error.NeverGivenBack;
        _ = loop.runOnceBlocking(5);
    }
    try page.run("TestUtils.gc();");
    try testing.expectEqual(@as(usize, 0), objects.resting());

    // A critical memory-pressure event.
    try twice(page, event);
    try testing.expect(objects.resting() >= round_size - 100);
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const notice: platform.PlatformEvent = .{ .kind = .memory_pressure, .memory_pressure = .critical };
    platform.adapter.postEvent(html.platform_state.of(realm) orelse return error.NoBrowserPlatform, &notice);
    _ = try page.browser.runEventLoopUntilIdle(give_up.hostCall(60_000));
    try testing.expectEqual(@as(usize, 0), objects.resting());

    // One that comes while the last round's events are dead and no collection has found them: its own does.
    try twice(page, event);
    try page.run(round(event));
    h.engine.notifyMemoryPressure(realm.agent orelse return error.NoAgent, .critical);
    try testing.expectEqual(@as(usize, 0), objects.resting());
}

test "node650: an event's storage nobody took goes at the next safe point, on an idle turn and at a critical memory-pressure event" {
    try h.onFreshThread(goes);
}

fn goesWhateverDied() !void {
    const page = try h.Page.open();
    defer page.close();
    const objects = try objectsOf(page);
    try twice(page, event);
    try testing.expect(objects.resting() >= round_size - 100);
    // One observer more is too little to say that the page makes no event any more. Many are: what the events left goes at the safe point
    // that ends these, though no event died.
    try page.run("new MutationObserver(() => {}); TestUtils.gc();");
    try testing.expect(objects.resting() >= round_size - 100);
    try page.run(other_objects);
    try testing.expect(objects.resting() <= other_objects_most);
}

test "node650: an event's storage nobody took goes at the next safe point that ends an object of any of the interfaces" {
    try h.onFreshThread(goesWhateverDied);
}

fn goesWithTheRealm() !void {
    const page = try h.Page.open();
    defer page.close();
    const objects = try objectsOf(page);
    try page.run("globalThis.frame = document.body.appendChild(document.createElement('iframe')); globalThis.many = () => { const E = frame.contentWindow.Event; for (let i = 0; i < 5000; i++) new E('x'); };");
    for (0..2) |_| {
        try page.run("many();");
        try page.run("TestUtils.gc();");
    }
    try testing.expect(objects.resting() >= round_size - 100);
    // The frame's realm is the only one that keeps any.
    const theirs = (objects.first orelse return error.NothingKept).realm;
    try testing.expect(objects.first.?.next == null);
    // HTML "destroy a child navigable" ends its document, and so its realm, in a task (dom.navigables).
    try page.run("frame.remove();");
    _ = try page.browser.runEventLoopBlocking(20);
    var at = objects.first;
    while (at) |one| : (at = one.next) try testing.expect(one.realm != theirs);
    try testing.expectEqual(@as(usize, 0), objects.resting());
    try twice(page, event);
    try testing.expect(objects.resting() >= round_size - 100);
}

test "node650: an event's storage goes with its realm" {
    try h.onFreshThread(goesWithTheRealm);
}

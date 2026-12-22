//! The storage of a realm's dead events and observers is its next ones' (GitHub #650; runtime.DeadObjects).
//!
//! A page that handles a message makes an event for it and drops it. The event holds nothing when it dies, and still its two
//! blocks went back to the heap and two like them were asked for: 365 of the 3,600 instructions of `new Event('x')` with the
//! event's death. What this file pins, beside tests/runtime/node650_dead_storage_test.zig and
//! tests/html/node650_reused_elements_test.zig, which pin the same of a document's elements:
//! - it engages: a page that goes on making and dropping events asks the heap for few;
//! - the storage goes to an object of the same interface of the same realm and to nothing else;
//! - an event made in it is one as any other, whatever was done to the dead one.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;

/// Objects a round makes and drops.
const round_size = 5000;

fn round(comptime made: []const u8) []const u8 {
    return "(function () { for (let i = 0; i < 5000; i++) { " ++ made ++ "; } })();";
}

const event = "new Event('x')";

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

fn engagesFor(comptime made: []const u8) !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = try scopeOf(page);
    try testing.expect(try askedOf(scope, page, round(made)) >= round_size);
    try twice(page, made);
    for (0..3) |_| {
        const asked = try askedOf(scope, page, round(made));
        // All but the newest were written into dead ones.
        try testing.expect(asked >= 512 and asked <= 1400);
        try page.run("TestUtils.gc();");
    }
}

fn engagesForEvents() !void {
    try engagesFor(event);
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

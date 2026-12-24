//! Lane evt657 round 42 (GitHub #947): an event that the browser made gets its wrapper in one entry into V8.
//!
//! A listener is handed the event's wrapper. The page's own event has one since `new Event()`; the browser's - a click's, a load's, a
//! timer's - is given one at its first listener, which the dispatch then keeps for the listeners after it. That entered the event's
//! realm, asked its cache for the wrapper twice, and held the new one by three handles in turn.
//!
//! The first test counts instructions: what the first listener of a click adds to it, beside what one adds to a page's own event,
//! which has its wrapper already. The second holds the wrapper of such an event to what a page may see and to the collector.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const instruction_count = @import("instruction_count");
const Fixture = @import("bind621_page.zig").Fixture;
const Page = @import("refcount_holders_helpers.zig").Page;

const calls = 2000;

/// The instructions of `body` for an element with `listeners` listeners, run `calls` times in the page, least of three.
fn costOf(fixture: *Fixture, comptime body: []const u8, comptime listeners: usize) !u64 {
    const source = std.fmt.comptimePrint("(() => {{ const el = document.createElement('b'); for (let i = 0; i < {d}; i++) el.addEventListener('click', () => {{}}); for (let i = 0; i < {d}; i++) {{ {s} }} return 'ok'; }})()", .{ listeners, calls, body });
    try fixture.expectOk(source);
    var least: u64 = std.math.maxInt(u64);
    for (0..3) |_| {
        var counter = try instruction_count.Counter.start();
        defer counter.deinit();
        try fixture.expectOk(source);
        least = @min(least, counter.read() / calls);
    }
    return least;
}

test "evt657 r42: the first listener of the browser's own event costs little more than that of a page's" {
    // What ThreadSanitizer does at each load and store of Crane's own code stands in both counts: a ratio of theirs says nothing.
    if (builtin.sanitize_thread) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    const click = "el.click();";
    const sent = "el.dispatchEvent(new PointerEvent('click', { bubbles: true, cancelable: true, composed: true }));";
    const of_click = try costOf(&fixture, click, 1) - try costOf(&fixture, click, 0);
    const of_sent = try costOf(&fixture, sent, 1) - try costOf(&fixture, sent, 0);
    errdefer std.debug.print("the first listener adds {d} to a click, and {d} to a page's own event\n", .{ of_click, of_sent });
    // 124 in a hundred before, 114 since (in the Debug build of a test): the wrapper itself is in it. The bound leaves room for what a
    // collection in one of the two counts adds.
    try testing.expect(of_click * 100 < of_sent * 133);
}

test "evt657 r42: the wrapper of a click's event is one, is the page's to keep, and lives as long as the dispatch needs it" {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\{
        \\  const el = document.createElement('div'), inner = el.appendChild(document.createElement('b')), seen = [], kept = [];
        \\  const say = (e) => {
        \\    if (seen.length === 0) e.mark = 'marked';
        \\    seen.push([e.mark, e === window.event, e.target === inner, e.currentTarget === el || e.currentTarget === inner, Object.getPrototypeOf(e) === PointerEvent.prototype].join());
        \\    TestUtils.gc();
        \\  };
        \\  el.addEventListener('click', say, true); inner.addEventListener('click', say); inner.addEventListener('click', { handleEvent: say }); el.onclick = say;
        \\  inner.click();
        \\  const one = seen.splice(0).join(';');
        \\  // One that the page keeps is the same object after the dispatch, and each click's is another.
        \\  inner.addEventListener('click', (e) => { kept.push(e); });
        \\  for (let i = 0; i < 3; i++) { seen.length = 0; inner.click(); }
        \\  TestUtils.gc();
        \\  const now = [new Set(kept).size, kept.every((e) => e.type === 'click' && e.eventPhase === 0 && e.mark === 'marked' && e.target === inner && e.currentTarget === null)].join();
        \\  const row = 'marked,true,true,true,true';
        \\  if (one !== [row, row, row, row].join(';') || now !== '3,true') throw new Error(JSON.stringify([one, now]));
        \\}
    );
    // In a frame, whose realm it is, and in a document that is no window's.
    try page.run(
        \\{
        \\  const w = document.body.appendChild(document.createElement('iframe')).contentWindow;
        \\  const e = w.document.body.appendChild(w.document.createElement('b')); let got;
        \\  e.addEventListener('click', (x) => { got = [x instanceof w.PointerEvent, x instanceof PointerEvent, x.view === w].join(); });
        \\  e.click(); const first = got; got = undefined; e.click();
        \\  const p = new DOMParser().parseFromString('<b>', 'text/html').querySelector('b'); let there;
        \\  p.addEventListener('click', (x) => { there = [x instanceof PointerEvent, x.view].join(); }); p.click();
        \\  if (first !== 'true,false,true' || got !== first || there !== 'true,') throw new Error(JSON.stringify([first, got, there]));
        \\}
    );
}

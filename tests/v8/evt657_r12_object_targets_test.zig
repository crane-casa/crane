//! Lane evt657 round 12 (GitHub #657): a listener of a target that is no node
//! - an EventTarget an application extends, an AbortSignal, a port - is called
//! the short way when script dispatches.
//!
//! The short call is handed `this` as the wrapper the target has, which its
//! caller keeps through every collection. A dispatch keeps the wrappers of its
//! path's nodes; of a target that is none it kept nothing, so each listener
//! went the general way, with a handle made for the target and one for the
//! event: 5,170 instructions a listener against 3,550 for the same one on an
//! element. But `target.dispatchEvent(event)` keeps both: the engine holds a
//! call's receiver in the calling frame as it holds its arguments.
//!
//! The first test counts the short call (Debug builds: ReadPathCounts.
//! callback_known_calls). The second has a target that only the frame holds
//! collected for between its listeners.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const fixture = @import("evt657_page.zig");

fn knownCalls(page: *fixture.Page) !u64 {
    if (comptime builtin.mode != .debug) return 0;
    return (try page.record()).read_path_counts.callback_known_calls;
}

const library =
    \\globalThis.log = [];
    \\globalThis.logged = () => log.splice(0).join(' ');
    \\globalThis.heard = function (e) { log.push([this === e.currentTarget, e.target === this, e.eventPhase, e === ev, event === e].join()); };
    \\class Store extends EventTarget { constructor() { super(); this.items = [1, 2]; } }
    \\globalThis.targets = {
    \\  plain: new EventTarget(),
    \\  store: new Store(),
    \\  signal: new AbortController().signal,
    \\  port: new MessageChannel().port1,
    \\  window,
    \\};
    \\globalThis.dispatch = (name) => { globalThis.ev = new Event('ping'); targets[name].dispatchEvent(ev); return logged(); };
;

test "evt657 r12: a listener on a target that is no node is called the short way by script's own dispatch" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ "'ok'");
    inline for (.{ "plain", "store", "signal", "port", "window" }) |name| {
        errdefer std.debug.print("target: {s}\n", .{name});
        try fixture.ok(page.realm, "targets." ++ name ++ ".addEventListener('ping', heard); 'ok'");
        const known = try knownCalls(&page);
        try fixture.expect(page.realm, "dispatch('" ++ name ++ "')", "true,true,2,true,true");
        if (comptime builtin.mode == .debug) try testing.expectEqual(known + 1, try knownCalls(&page));
    }
    // An event handler, and an object.
    const known = try knownCalls(&page);
    try fixture.expect(page.realm,
        \\targets.signal.onabort = function (e) { log.push('onabort', this === e.target); return false; };
        \\targets.signal.addEventListener('abort', { handleEvent(e) { log.push('object', e.currentTarget === targets.signal); } });
        \\targets.signal.dispatchEvent(new Event('abort', { cancelable: true })); logged()
    , "onabort true object true");
    if (comptime builtin.mode == .debug) try testing.expectEqual(known + 2, try knownCalls(&page));
}

test "evt657 r12: a target that only the dispatching frame holds is the same object for each of its listeners" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++
        \\
        \\globalThis.churn = () => { TestUtils.gc(); let a; for (let i = 0; i < 300; i++) a = new Array(2000).fill(i); TestUtils.gc(); };
        \\globalThis.lonely = (Type) => {
        \\  const target = new Type();
        \\  target.mark = { of: Type.name };
        \\  for (let i = 0; i < 3; i++) target.addEventListener('ping', function (e) { churn(); log.push(this.mark.of + i, e.target.mark === this.mark, this === e.currentTarget); });
        \\  return target;
        \\};
        \\'ok'
    );
    try fixture.expect(page.realm, "lonely(EventTarget).dispatchEvent(new Event('ping')); logged()", "EventTarget0 true true EventTarget1 true true EventTarget2 true true");
    try fixture.expect(page.realm, "lonely(class Bus extends EventTarget {}).dispatchEvent(new Event('ping')); logged()", "Bus0 true true Bus1 true true Bus2 true true");
    try fixture.expect(page.realm, "EventTarget.prototype.dispatchEvent.call(lonely(EventTarget), new Event('ping')); logged()", "EventTarget0 true true EventTarget1 true true EventTarget2 true true");
    try fixture.expect(page.realm, "Reflect.apply(EventTarget.prototype.dispatchEvent, lonely(EventTarget), [new Event('ping')]); logged()", "EventTarget0 true true EventTarget1 true true EventTarget2 true true");
    // The user agent's dispatch, which no frame makes, keeps what it needs
    // itself.
    try fixture.ok(page.realm, "globalThis.held = lonely(EventTarget); globalThis.ping = new Event('ping'); 'ok'");
    _ = try fixture.fireFromNative(page.realm, "held", "ping");
    try fixture.expect(page.realm, "logged()", "EventTarget0 true true EventTarget1 true true EventTarget2 true true");
}

test "evt657 r12: an isolated world's dispatch hands the page's listeners the page's wrapper of the target" {
    var page = try fixture.Page.make();
    defer page.end();
    // A document is in every world, and the window is each world's own: what
    // both reach is an element, whose dispatch from the other world must not
    // pass that world's wrapper for the page's.
    try fixture.ok(page.realm, library ++ "document.body.addEventListener('ping', function (e) { log.push(this === document.body, e.target === document.body, e.type); }); addEventListener('ping', function (e) { log.push('window', this === window, e.currentTarget === window); }); 'ok'");
    const world = try page.world(3);
    try fixture.ok(world, "document.body.dispatchEvent(new Event('ping', { bubbles: true })); 'ok'");
    try fixture.expect(page.realm, "logged()", "true true ping window true true");
    try fixture.expect(world, "let seen = ''; const own = new EventTarget(); own.addEventListener('ping', function (e) { seen = [this === own, e.target === own].join(); }); own.dispatchEvent(new Event('ping')); seen", "true,true");
}

//! Lane evt657 round 14 (GitHub #873, #657): dispatchEvent() is answered without
//! the generic callback, and a target whose event path is itself has a dispatch
//! of its own.
//!
//! An application's own EventTarget, an AbortSignal, a port, the Window: none
//! is in a tree, so an event there is at its target in both passes, with
//! nothing to retarget, activate or clear. It went through the whole algorithm
//! all the same, below a callback that asked again what the two wrappers it was
//! given say: an event nobody hears took 1,750 instructions, five times what
//! it takes in Chrome.
//!
//! The first test counts the direct call (Debug builds: ReadPathCounts.
//! direct_member_calls). The second tells the same stories with the direct
//! call and without it, and the third has what is no such call answered as
//! before.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const fixture = @import("evt657_page.zig");

const library =
    \\globalThis.log = [];
    \\globalThis.logged = () => log.splice(0).join(' ');
    \\class Store extends EventTarget { constructor() { super(); this.items = [1, 2]; } }
    \\globalThis.targets = {
    \\  plain: new EventTarget(),
    \\  store: new Store(),
    \\  signal: new AbortController().signal,
    \\  port: new MessageChannel().port1,
    \\  window,
    \\  element: document.body.appendChild(document.createElement('div')),
    \\};
    \\// What a page can read of an event.
    \\globalThis.look = (e, on) => [e.target === on, e.currentTarget === on, e.eventPhase, e.composedPath().length, e.isTrusted].join();
    \\globalThis.thrown = (call) => { try { call(); return 'nothing'; } catch (error) { return error.name; } };
;

fn directCalls(page: *fixture.Page) !u64 {
    if (comptime builtin.mode != .debug) return 0;
    return (try page.record()).read_path_counts.direct_member_calls;
}

test "evt657 r14: dispatchEvent of an event a page made, on a target it has, is one direct call" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ "'ok'");
    inline for (.{ "plain", "store", "signal", "port", "window", "element" }) |name| {
        errdefer std.debug.print("target: {s}\n", .{name});
        // Nobody hears it, and then somebody does.
        try fixture.ok(page.realm, "globalThis.on = targets." ++ name ++ "; globalThis.ev = new Event('ping'); 'ok'");
        var direct = try directCalls(&page);
        try fixture.expect(page.realm, "on.dispatchEvent(ev)", "true");
        if (comptime builtin.mode == .debug) try testing.expectEqual(direct + 1, try directCalls(&page));
        try fixture.expect(page.realm, "ev.target === on", "true");
        try fixture.ok(page.realm, "on.onping = (e) => log.push(e === ev); on.addEventListener('ping', on.onping); 'ok'");
        direct = try directCalls(&page);
        try fixture.expect(page.realm, "on.dispatchEvent(ev)", "true");
        if (comptime builtin.mode == .debug) try testing.expectEqual(direct + 1, try directCalls(&page));
        try fixture.expect(page.realm, "on.removeEventListener('ping', on.onping); logged()", "true");
    }
}

/// Each on an EventTarget, an AbortSignal, a port and the Window, `on`, with no
/// listener yet, and the event `ev`.
const stories = [_]struct { []const u8, []const u8 }{
    // Nobody hears it: what is left of the dispatch.
    .{ "log.push(on.dispatchEvent(ev), look(ev, on))", "true true,false,0,0,false" },
    // Both passes, at the target.
    .{
        "for (const capture of [false, true, false]) on.addEventListener('ping', (e) => log.push(capture, look(e, on)), capture); log.push(on.dispatchEvent(ev), look(ev, on))",
        "true true,true,2,1,false false true,true,2,1,false false true,true,2,1,false true true,false,0,0,false",
    },
    // Of another type, and one that was taken away.
    .{ "const f = () => log.push('f'); on.addEventListener('pong', f); on.addEventListener('ping', f); on.removeEventListener('ping', f); log.push(on.dispatchEvent(ev), look(ev, on))", "true true,false,0,0,false" },
    // stopPropagation() ends the pass it is called in, and is forgotten.
    .{ "on.addEventListener('ping', (e) => { log.push('a'); e.stopPropagation(); }, true); on.addEventListener('ping', () => log.push('b'), true); on.addEventListener('ping', () => log.push('c')); log.push(on.dispatchEvent(ev), ev.cancelBubble)", "a b true false" },
    .{ "on.addEventListener('ping', (e) => { log.push('a'); e.stopImmediatePropagation(); }, true); on.addEventListener('ping', () => log.push('b'), true); on.dispatchEvent(ev)", "a" },
    // Set before the dispatch, it is heard by nobody, once.
    .{ "on.addEventListener('ping', () => log.push('heard')); ev.stopPropagation(); log.push(on.dispatchEvent(ev), ev.cancelBubble); on.dispatchEvent(ev)", "true false heard" },
    .{ "ev.stopPropagation(); on.dispatchEvent(ev); on.addEventListener('ping', () => log.push('heard')); on.dispatchEvent(ev)", "heard" },
    // Canceled: in a listener, in a passive one, before, and where it cannot be.
    .{ "on.addEventListener('ping', (e) => e.preventDefault()); log.push(on.dispatchEvent(ev), on.dispatchEvent(new Event('ping')), ev.defaultPrevented)", "false true true" },
    .{ "on.addEventListener('ping', (e) => { e.preventDefault(); e.returnValue = false; }, { passive: true }); log.push(on.dispatchEvent(ev))", "true" },
    .{ "ev.preventDefault(); log.push(on.dispatchEvent(ev), on.dispatchEvent(ev), ev.defaultPrevented)", "false false true" },
    // The list as each pass finds it.
    .{ "const late = () => log.push('late'); on.addEventListener('ping', () => { log.push('first'); on.addEventListener('ping', late); on.addEventListener('ping', () => log.push('never'), true); }, { capture: true, once: true }); on.dispatchEvent(ev)", "first late" },
    .{ "const gone = () => log.push('gone'); on.addEventListener('ping', gone); on.addEventListener('ping', () => { log.push('first'); on.removeEventListener('ping', gone); }, true); on.dispatchEvent(ev)", "first" },
    .{ "on.addEventListener('ping', () => log.push('once'), { once: true }); on.dispatchEvent(ev); on.dispatchEvent(ev)", "once" },
    // A dispatch from a listener: of this event it throws, of another it runs.
    .{ "on.addEventListener('ping', () => log.push(thrown(() => on.dispatchEvent(ev)), look(ev, on))); on.addEventListener('pong', (e) => log.push('pong', look(e, on))); on.addEventListener('ping', () => on.dispatchEvent(new Event('pong'))); on.dispatchEvent(ev)", "InvalidStateError true,true,2,1,false pong true,true,2,1,false" },
    // What a listener throws is reported, and the dispatch goes on.
    .{ "onerror = (message, file, line, column, error) => { log.push('reported', error); return true; }; on.addEventListener('ping', () => { throw 'a'; }); on.addEventListener('ping', () => log.push('next')); log.push(on.dispatchEvent(ev)); onerror = null", "reported a next true" },
    // Not initialized; then it is.
    .{ "const old = document.createEvent('Event'); log.push(thrown(() => on.dispatchEvent(old))); old.initEvent('ping', false, false); on.addEventListener('ping', (e) => log.push(e.type)); log.push(on.dispatchEvent(old))", "InvalidStateError ping true" },
    // Events with another target of their own.
    .{ "const other = targets.element, over = new MouseEvent('ping', { relatedTarget: other }); on.addEventListener('ping', (e) => log.push(e.relatedTarget === other, look(e, on))); on.dispatchEvent(over); log.push(over.relatedTarget === other, look(over, on))", "true true,true,2,1,false true true,false,0,0,false" },
    .{ "const self = new FocusEvent('ping', { relatedTarget: on === window ? null : on }); on.addEventListener('ping', (e) => log.push(e.relatedTarget === (on === window ? null : on))); on.dispatchEvent(self)", "true" },
    // The same event at another target: the last is the one it keeps.
    .{ "const second = new EventTarget(); second.addEventListener('ping', (e) => log.push(e.target === second)); on.dispatchEvent(ev); second.dispatchEvent(ev); log.push(ev.target === second); on.dispatchEvent(ev); log.push(ev.target === on)", "true true true" },
    // A subclass of Event, and an object with a handleEvent.
    .{ "class Changed extends Event { constructor() { super('ping'); this.detail = 7; } } on.addEventListener('ping', { handleEvent(e) { log.push(e.detail, e instanceof Changed); } }); log.push(on.dispatchEvent(new Changed()))", "7 true true" },
    // window.event, and `this`.
    .{ "on.addEventListener('ping', function (e) { log.push(event === e, this === on); }); on.dispatchEvent(ev); log.push(window.event === undefined)", "true true true" },
};

test "evt657 r14: an event at a target that stands alone is what it was, dispatched directly and generically" {
    for ([_]bool{ true, false }) |direct| {
        const how = dom.node_steps.overrideDirectForTest(direct);
        defer how.restore();
        var page = try fixture.Page.make();
        defer page.end();
        try fixture.ok(page.realm, library ++ "'ok'");
        for (stories) |story| {
            for ([_][]const u8{ "new EventTarget()", "new targets.store.constructor()", "new AbortController().signal", "new MessageChannel().port1", "window", "document.createElement('div')" }) |target| {
                errdefer std.debug.print("direct: {}, target: {s}\n", .{ direct, target });
                var source: [2048]u8 = undefined;
                // The Window's listeners go with a controller of the story's.
                try fixture.expect(page.realm, try std.fmt.bufPrint(&source,
                    \\(() => {{
                    \\  const ev = new Event('ping', {{ cancelable: true }}), made = {s}, ends = new AbortController();
                    \\  const add = EventTarget.prototype.addEventListener;
                    \\  made.addEventListener = function (type, callback, options) {{ add.call(this, type, callback, typeof options === 'object' ? {{ ...options, signal: ends.signal }} : {{ capture: !!options, signal: ends.signal }}); }};
                    \\  const on = made;
                    \\  {s};
                    \\  delete made.addEventListener;
                    \\  ends.abort();
                    \\  return logged();
                    \\}})()
                , .{ target, story[0] }), story[1]);
            }
        }
    }
}

test "evt657 r14: what the user agent fires at a target that stands alone is trusted, and heard in both passes" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ "'ok'");
    try fixture.expect(page.realm,
        \\const controller = new AbortController(), signal = controller.signal;
        \\signal.addEventListener('abort', (e) => log.push('bubble', look(e, signal)));
        \\signal.addEventListener('abort', (e) => log.push('capture', look(e, signal), e.type), true);
        \\signal.onabort = (e) => { log.push('handler', e.bubbles, e.cancelable); globalThis.kept = e; };
        \\controller.abort(); log.push(look(kept, signal)); logged()
    , "capture true,true,2,1,true abort bubble true,true,2,1,true handler false false true,false,0,0,true");
    // The legacy name of a type is a trusted event's alone, and only where
    // nobody listens for the type.
    try fixture.ok(page.realm, "globalThis.on = new EventTarget(); globalThis.ends = new Event('animationend'); on.addEventListener('webkitAnimationEnd', (e) => log.push(e.type, look(e, on))); on.dispatchEvent(ends); 'ok'");
    try fixture.expect(page.realm, "logged()", "");
    _ = try fixture.fireFromNative(page.realm, "on", "ends");
    try fixture.expect(page.realm, "log.push(ends.type); logged()", "webkitAnimationEnd true,true,2,1,true animationend");
    try fixture.ok(page.realm, "on.addEventListener('animationend', (e) => log.push(e.type), true); 'ok'");
    _ = try fixture.fireFromNative(page.realm, "on", "ends");
    try fixture.expect(page.realm, "logged()", "animationend webkitAnimationEnd");
}

test "evt657 r14: a dispatchEvent that is no such call is the generic callback's" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(page.realm, library ++ "globalThis.dispatch = EventTarget.prototype.dispatchEvent; globalThis.on = new EventTarget(); on.addEventListener('ping', (e) => log.push('on')); addEventListener('ping', (e) => log.push('window')); 'ok'");
    // A receiver that is none, or no EventTarget; an implied one.
    try fixture.expect(page.realm, "[{}, 1, Object.create(on), new Proxy(on, {}), new Event('ping'), Event.prototype].map((self) => thrown(() => dispatch.call(self, new Event('ping')))).join()", "TypeError,TypeError,TypeError,TypeError,TypeError,TypeError");
    try fixture.expect(page.realm, "dispatch.call(undefined, new Event('ping')); dispatch.call(null, new Event('ping')); dispatch(new Event('ping')); dispatchEvent(new Event('ping')); logged()", "window window window window");
    // An argument that is no Event, and none.
    try fixture.expect(page.realm, "[undefined, null, {}, 'ping', on, document.body, new Proxy(new Event('ping'), {}), Object.create(new Event('ping'))].map((event) => thrown(() => on.dispatchEvent(event))).join()", "TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError");
    try fixture.expect(page.realm, "thrown(() => on.dispatchEvent())", "TypeError");
    // More arguments than it takes.
    try fixture.expect(page.realm, "on.dispatchEvent(new Event('ping'), 1, 2); logged()", "on");
    // Another realm's target, event and function.
    try fixture.ok(frame, "globalThis.log = []; globalThis.target = new EventTarget(); target.addEventListener('ping', (e) => log.push(e.constructor === Event, e.target === target)); globalThis.event2 = new Event('ping'); globalThis.dispatch2 = EventTarget.prototype.dispatchEvent; 'ok'");
    for ([_][]const u8{ "target", "event2", "dispatch2" }) |name| {
        const value = try fixture.global(frame, name);
        defer @import("v8").ffi.v8_Global_Dispose(value);
        try fixture.setGlobal(page.realm, name, value);
    }
    try fixture.expect(page.realm, "[target.dispatchEvent(new Event('ping')), on.dispatchEvent(event2), dispatch2.call(on, new Event('ping')), dispatch.call(target, event2), logged()].join()", "true,true,true,true,on on");
    try fixture.expect(frame, "log.join()", "false,true,true,true");
    // An event that is being dispatched, at any target.
    try fixture.expect(page.realm, "on.addEventListener('ping', (e) => log.push(thrown(() => new EventTarget().dispatchEvent(e)), thrown(() => document.body.dispatchEvent(e)), thrown(() => dispatchEvent(e)))); on.dispatchEvent(new Event('ping')); logged()", "on InvalidStateError InvalidStateError InvalidStateError");
}

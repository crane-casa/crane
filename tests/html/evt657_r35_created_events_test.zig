//! Lane evt657 round 35 (GitHub #947): createEvent('Event') and initEvent() write the event where its State is.
//!
//! createEvent() ran the constructor of the interface with an empty type, which it looked up and kept; initEvent() looked its
//! own type up in the table of the types that specifications name, though a dispatch asks for the type's key itself: 600 of the
//! 3,050 instructions of the two and the event's life, where Chrome 160 takes 2,710 for all.
//!
//! The first test counts instructions: those of an initEvent() whose type the event has room for, beside one whose type is too long
//! for it, which is looked up in the table and copied as both were. (It counted a new event of each way to make one, until `new
//! Event()` itself took less.) The second holds both ways to make an event to what a page may see of one, and the third initializes
//! events again and again with types of every length.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const engine = @import("engine");
const instruction_count = @import("instruction_count");
const Fixture = @import("bind621_page.zig").Fixture;

const calls = 2000;

/// The instructions of `body`, run `calls` times in the page, least of three.
fn costOf(fixture: *Fixture, comptime body: []const u8) !u64 {
    const source = std.fmt.comptimePrint("(() => {{ for (let i = 0; i < {d}; i++) {{ {s} }} return 'ok'; }})()", .{ calls, body });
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

test "evt657 r35: initEvent() writes a type that the event has room for with no look at the table of types" {
    // What ThreadSanitizer does at each load and store of Crane's own code stands in both counts: a ratio of theirs says nothing.
    if (builtin.sanitize_thread) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // One event, initialized again and again: nothing is made for either, and so nothing is collected.
    try fixture.expectOk("globalThis.initialized = document.createEvent('Event'); 'ok'");
    const written = try costOf(&fixture, "initialized.initEvent('ping', true, true);");
    const looked_up = try costOf(&fixture, "initialized.initEvent('an event of a page whose name is longer than there is room for', true, true);");
    errdefer std.debug.print("a type there is room for: {d} instructions, a longer one: {d}\n", .{ written, looked_up });
    try testing.expect(written * 100 < looked_up * 80);
}

const answers = [_]struct { []const u8, []const u8 }{
    .{
        "const e = document.createEvent('Event'); [e.type, e.bubbles, e.cancelable, e.composed, e.defaultPrevented, e.returnValue, e.cancelBubble, e.isTrusted, e.eventPhase, e.target, e.srcElement, e.currentTarget, e.timeStamp > 0, e.composedPath().length, Object.getPrototypeOf(e) === Event.prototype]",
        ",false,false,false,false,true,false,false,0,,,,true,0,true",
    },
    .{ "['event', 'EVENTS', 'HTMLEvents', 'hTmLeVeNtS'].map((name) => Object.getPrototypeOf(document.createEvent(name)) === Event.prototype).join()", "true,true,true,true" },
    .{ "['UIEvents', 'MouseEvents', 'CustomEvent', 'KeyboardEvent', 'MessageEvent', 'FocusEvent'].map((name) => document.createEvent(name)[Symbol.toStringTag]).join()", "UIEvent,MouseEvent,CustomEvent,KeyboardEvent,MessageEvent,FocusEvent" },
    .{ "['', 'Even', 'Event ', 'Eventx', 'EventTarget'].map((name) => throwsIn(DOMException, () => document.createEvent(name))).join()", ",,,," },
    // Not initialized: it cannot be sent, whatever it has been given.
    .{ "const e = document.createEvent('Event'); let first; try { el.dispatchEvent(e); } catch (x) { first = x.name; } e.initEvent('ping'); [first, el.dispatchEvent(e), e.type, e.bubbles, e.cancelable]", "InvalidStateError,true,ping,false,false" },
    // Initialized again: the flags go, and so does the target.
    .{ "const e = new Event('one', { bubbles: true, cancelable: true }); e.preventDefault(); e.stopImmediatePropagation(); const was = [e.defaultPrevented, e.cancelBubble]; e.initEvent('two', false, true); [...was, e.type, e.bubbles, e.cancelable, e.defaultPrevented, e.cancelBubble, e.returnValue, e.composed]", "true,true,two,false,true,false,false,true,false" },
    .{ "const e = document.createEvent('Event'); e.initEvent('ping', true, true); el.dispatchEvent(e); const sent = e.target === el; e.initEvent('pong'); [sent, e.target, e.type, e.bubbles]", "true,,pong,false" },
    // Nothing while it is sent.
    .{ "const e = document.createEvent('Event'); e.initEvent('ping', true); let inside; el.addEventListener('ping', (x) => { x.initEvent('other', false, true); inside = [x.type, x.bubbles, x.cancelable]; }, { once: true }); el.dispatchEvent(e); [...inside, e.type]", "ping,true,false,ping" },
    // Heard by a type that the engine lists, one that it does not, and one that is long.
    .{ "['click', 'ping', 'DOMContentLoaded', 'an event of a page whose name is longer than there is room for'].map((type) => { let n = 0; const f = () => { n++; }; el.addEventListener(type, f); const e = document.createEvent('Event'); e.initEvent(type, true, true); el.dispatchEvent(e); el.removeEventListener(type, f); return n + e.type.length; }).join()", "6,5,17,63" },
    .{ "const e = document.createEvent('Event'); [undefined, null, 5, { toString: () => 'made' }].map((type) => { e.initEvent(type); return e.type; }).join()", "undefined,null,5,made" },
    .{ "const e = document.createEvent('Event'); throwsIn(TypeError, () => e.initEvent()) + ',' + Event.prototype.initEvent.length", ",1" },
    .{ "const e = document.createEvent('Event'); e.initEvent('\\u00e9\\u4e2d\\ud83d\\ude00'); e.type === '\\u00e9\\u4e2d\\ud83d\\ude00'", "true" },
    // One of another interface, and one of a page's own.
    .{ "const m = document.createEvent('MouseEvents'); m.initEvent('move', true); class Own extends Event { constructor() { super('own'); } } const o = new Own(); o.initEvent('next', true); [m.type, m.bubbles, m.screenX, o.type, o.bubbles, o instanceof Own]", "move,true,0,next,true,true" },
};

test "evt657 r35: an event of createEvent() is as the standard has it, and as the generic callback makes it" {
    for ([_]bool{ true, false }) |by_direct| {
        const how = dom.node_steps.overrideDirectForTest(by_direct);
        defer how.restore();
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk("globalThis.el ??= document.body.appendChild(document.createElement('b')); 'ok'");
        for (answers) |case| {
            errdefer std.debug.print("direct: {}, {s}\n", .{ by_direct, case[0] });
            var source: [3600]u8 = undefined;
            try fixture.expectOk(try std.fmt.bufPrint(&source, "{{ const got = String(eval({f})); got === {f} ? 'ok' : got }}", .{ std.json.fmt(case[0], .{}), std.json.fmt(case[1], .{}) }));
        }
    }
}

test "evt657 r35: an event is initialized with types of every length, one after another, whatever is collected between them" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.el = document.body.appendChild(document.createElement('b')); globalThis.events = []; globalThis.seed = 7;
        \\globalThis.steps = (count) => {
        \\  const wrong = [], next = (n) => { seed = (seed * 48271) % 2147483647; return seed % n; };
        \\  const letters = 'abcdefghijklmnopqrstuvwxyz', listed = ['click', 'load', 'DOMContentLoaded', 'webkitTransitionEnd', 'x'];
        \\  const typeOf = () => { if (next(5) === 0) return listed[next(listed.length)]; let t = ''; for (let n = next(40); n > 0; n--) t += letters[next(26)]; return t; };
        \\  for (let i = 0; i < count; i++) {
        \\    const at = next(50);
        \\    if (!events[at] || next(4) === 0) events[at] = { e: next(3) ? document.createEvent('Event') : new Event('made'), type: undefined };
        \\    const one = events[at], type = typeOf(), bubbles = next(2) === 0, cancelable = next(2) === 0;
        \\    one.e.initEvent(type, bubbles, cancelable); one.type = type;
        \\    let heard = 0; const f = (x) => { if (x.type === type) heard++; };
        \\    if (next(3) === 0) { el.addEventListener(type, f); el.dispatchEvent(one.e); el.removeEventListener(type, f); if (heard !== 1) wrong.push('not heard: ' + type); }
        \\    if (one.e.type !== type || one.e.bubbles !== bubbles || one.e.cancelable !== cancelable) wrong.push(type + ': ' + one.e.type);
        \\  }
        \\  for (const one of events) if (one && one.e.type !== one.type) wrong.push('at the end: ' + one.type);
        \\  return wrong.slice(0, 3).join('; ') || 'ok';
        \\};
        \\'ok'
    );
    for (0..4) |_| {
        try fixture.expectOk("steps(1500)");
        try fixture.collect();
    }
    try fixture.expectOk("steps(100)");
}

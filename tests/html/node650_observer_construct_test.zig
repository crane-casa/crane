//! What an observer asks the engine for when it is constructed, and addEventListener() when it is given a listener
//! (GitHub #650).
//!
//! An IDL callback function value keeps its callback context, the incumbent realm of the moment (WebIDL 3.2.19 step 2).
//! V8 finds that realm by walking the stack to the topmost script frame: 960 of the 5,900 instructions of
//! `new ResizeObserver(f)`. HTML's "incumbent settings object" is that context only while no script function newer than the
//! callback's call is on the stack, and a function whose code is script's is on it from the call's first step to its last.
//! So nothing can ask for the context an observer or a listener keeps with one: the callback's return type is undefined,
//! whose conversion runs nothing once the function has returned.
//!
//! What this file pins:
//! - none is asked for with a function of script's, whatever kind it is;
//! - one is with every other callable - a built-in, a bound function, a proxy, an object with a handleEvent, which is
//!   found at each call and may be any of them - and a built-in that asks who the incumbent is hears the realm that gave it
//!   to the observer or the target, as before.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const loop_settle = @import("loop_settle.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const observers = .{ "MutationObserver", "ResizeObserver", "IntersectionObserver", "PerformanceObserver" };

/// How many of a hundred constructions with `callback` asked for the incumbent realm.
fn asked(fixture: *Fixture, comptime name: []const u8, comptime callback: []const u8) !i64 {
    const before = try fixture.counter("incumbent_realm_asks");
    try fixture.expectOk(comptime loopOf("if (new " ++ name ++ "(" ++ callback ++ ") instanceof " ++ name ++ ") k++;"));
    return try fixture.counter("incumbent_realm_asks") - before;
}

test "an observer given a function of script's asks for no incumbent realm, and one given any other callable does" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.plain = function () {}; globalThis.later = async () => {}; globalThis.steps = function* () {};
        \\globalThis.Class = class {}; globalThis.made = new Function(''); globalThis.bound = plain.bind(null); globalThis.proxy = new Proxy(plain, {});
        \\'ok'
    );
    inline for (observers) |name| {
        inline for (.{ "plain", "() => i", "later", "steps", "Class", "made" }) |callback| {
            const times = try asked(&fixture, name, callback);
            errdefer std.debug.print("{s} with {s}: asked {d} times\n", .{ name, callback, times });
            try testing.expectEqual(@as(i64, 0), times);
        }
        inline for (.{ "bound", "proxy", "Math.max", "document.createElement" }) |callback| {
            const times = try asked(&fixture, name, callback);
            errdefer std.debug.print("{s} with {s}: asked {d} times\n", .{ name, callback, times });
            try testing.expectEqual(@as(i64, 100), times);
        }
    }
}

test "a listener that is a function of script's asks for no incumbent realm, and any other one does" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.plain = function () {}; globalThis.steps = function* () {}; globalThis.Class = class {}; globalThis.bound = plain.bind(null);
        \\globalThis.object = { handleEvent() {} }; globalThis.nothing = {}; globalThis.native = { handleEvent: Math.max };
        \\'ok'
    );
    const Case = struct { callback: []const u8, times: i64 };
    inline for ([_]Case{
        .{ .callback = "plain", .times = 0 },
        .{ .callback = "() => i", .times = 0 },
        .{ .callback = "steps", .times = 0 },
        .{ .callback = "Class", .times = 0 },
        .{ .callback = "bound", .times = 100 },
        .{ .callback = "Math.max", .times = 100 },
        .{ .callback = "new Proxy(plain, {})", .times = 100 },
        .{ .callback = "object", .times = 100 },
        .{ .callback = "nothing", .times = 100 },
        .{ .callback = "native", .times = 100 },
    }) |case| {
        const before = try fixture.counter("incumbent_realm_asks");
        try fixture.expectOk(comptime loopOf("{ const c = " ++ case.callback ++ "; el.addEventListener('x', c); el.removeEventListener('x', c); k++; }"));
        const times = try fixture.counter("incumbent_realm_asks") - before;
        errdefer std.debug.print("{s}: asked {d} times\n", .{ case.callback, times });
        try testing.expectEqual(case.times, times);
    }
}

test "a built-in listener is the realm's that added it, a function of script's its own" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.heard = [];
        \\globalThis.frame = document.body.appendChild(document.createElement('iframe'));
        \\const theirs = frame.contentWindow;
        \\onmessage = (e) => heard.push(e.data + ': ' + (e.source === theirs ? 'theirs' : e.source === window ? 'ours' : String(e.source)));
        \\globalThis.ours = () => postMessage('our function', '*');
        \\theirs.eval(`
        \\  const posts = (text) => parent.Reflect.apply.bind(null, parent.postMessage, parent, [text, '*']);
        \\  parent.el.addEventListener('ping', posts('built-in'));
        \\  parent.el.addEventListener('ping', { handleEvent: posts('an object with one') });
        \\  parent.el.addEventListener('ping', () => parent.postMessage('their function', '*'));
        \\  parent.el.addEventListener('ping', parent.ours);
        \\`);
        \\el.dispatchEvent(new Event('ping')); el.dispatchEvent(new Event('ping'));
        \\'ok'
    );
    try loop_settle.settle(fixture.browser);
    try fixture.expectOk(
        \\const round = ['built-in: theirs', 'an object with one: theirs', 'their function: theirs', 'our function: ours'];
        \\heard.join('; ') === [...round, ...round].join('; ') ? 'ok' : heard.join('; ')
    );
}

test "a built-in callback is the realm's that gave it to the observer, a function of script's its own" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.heard = [];
        \\globalThis.frame = document.body.appendChild(document.createElement('iframe'));
        \\const theirs = frame.contentWindow;
        \\onmessage = (e) => heard.push(e.data + ': ' + (e.source === theirs ? 'theirs' : e.source === window ? 'ours' : String(e.source)));
        \\globalThis.ours = () => postMessage('our function', '*');
        \\// The frame's script constructs this page's observers: with a call of postMessage that has no script frame, and with
        \\// functions of each realm.
        \\theirs.eval(`
        \\  const observe = (callback) => new parent.MutationObserver(callback).observe(parent.el, { attributes: true });
        \\  observe(parent.Reflect.apply.bind(null, parent.postMessage, parent, ['built-in', '*']));
        \\  observe(() => parent.postMessage('their function', '*'));
        \\  observe(parent.ours);
        \\`);
        \\el.setAttribute('title', 'changed');
        \\'ok'
    );
    try loop_settle.settle(fixture.browser);
    try fixture.expectOk("heard.join('; ') === 'built-in: theirs; their function: theirs; our function: ours' ? 'ok' : heard.join('; ')");
}

//! Lane evt657 round 11 (GitHub #854, #851): an event handler - `onclick`,
//! `onmessage`, `onload` - is called the way a listener is.
//!
//! Its listener's callback is the event handler processing algorithm (HTML
//! 8.1.8.1), which reads what the handler returns: exactly false cancels the
//! event, or exactly true for an error at a global. For that one look every
//! handler's call went the general way, with a handle of its own for the
//! function, for each context, each argument and the result: 9,283
//! instructions an event against 3,619 for the same function added with
//! addEventListener, and Chrome's 5,908. The call itself answers now whether
//! the value is exactly true or false (engine.CallbackFunction.return_boolean).
//!
//! So each case here runs twice, dispatched by script and by the user agent,
//! whose dispatches call a handler in two different ways, and answers the
//! same. The first test counts the short call (Debug builds:
//! ReadPathCounts.callback_known_calls).

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const fixture = @import("evt657_page.zig");

const library =
    \\globalThis.log = [];
    \\globalThis.logged = () => log.splice(0).join(' ');
    \\globalThis.el = document.body.appendChild(document.createElement('div'));
    \\globalThis.make = (type = 'click', init = {}) => new Event(type, { bubbles: true, cancelable: true, ...init });
    \\onerror = (message, file, line, column, error) => { log.push('reported ' + (error && error.name)); return true; };
;

fn knownCalls(page: *fixture.Page) !u64 {
    if (comptime builtin.mode != .debug) return 0;
    return (try page.record()).read_path_counts.callback_known_calls;
}

/// `setup` in the page's realm, then the event `event` makes, as `ev`,
/// dispatched at `target` by script, and then another by the user agent;
/// `says` is what each leaves, evaluated after it.
fn both(page: *fixture.Page, comptime setup: []const u8, target: []const u8, event: []const u8, says: []const u8, expected: []const u8) !void {
    errdefer std.debug.print("handler: {s}\n", .{setup});
    try fixture.ok(page.realm, setup ++ "\n;'ok'");
    var source: [512]u8 = undefined;
    try fixture.ok(page.realm, try std.fmt.bufPrint(&source, "globalThis.ev = {s}; {s}.dispatchEvent(ev); 'ok'", .{ event, target }));
    fixture.expect(page.realm, says, expected) catch |err| {
        std.debug.print("dispatched by script\n", .{});
        return err;
    };
    try fixture.ok(page.realm, try std.fmt.bufPrint(&source, "globalThis.ev = {s}; 'ok'", .{event}));
    _ = try fixture.fireFromNative(page.realm, target, "ev");
    fixture.expect(page.realm, says, expected) catch |err| {
        std.debug.print("fired by the user agent\n", .{});
        return err;
    };
}

test "evt657 r11: an event handler script's dispatch reaches is called the short way a listener is" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ "el.onclick = function (e) { log.push([this === el, e === ev, arguments.length, event === e, e.eventPhase].join()); }; 'ok'");
    var before = try knownCalls(&page);
    try fixture.expect(page.realm, "globalThis.ev = make(); el.dispatchEvent(ev); logged()", "true,true,1,true,2");
    if (comptime builtin.mode == .debug) try testing.expectEqual(before + 1, try knownCalls(&page));
    // The same function each time: nothing about it is asked again.
    before = try knownCalls(&page);
    try fixture.expect(page.realm, "el.dispatchEvent(ev); el.dispatchEvent(ev); logged()", "true,true,1,true,2 true,true,1,true,2");
    if (comptime builtin.mode == .debug) try testing.expectEqual(before + 2, try knownCalls(&page));
}

test "evt657 r11: exactly false cancels, whatever else a handler returns does not" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ "'ok'");
    try both(&page, "el.onclick = () => false;", "el", "make()", "ev.defaultPrevented", "true");
    // An event that cannot be canceled.
    try both(&page, "el.onclick = () => false;", "el", "make('click', { cancelable: false })", "ev.defaultPrevented", "false");
    try both(&page, "globalThis.results = [true, undefined, null, 0, '', NaN, 0n, new Boolean(false), {}, Promise.resolve(false)]; globalThis.at = 0; el.onclick = () => results[at++];", "el", "make()", "at === 0 ? '' : String(ev.defaultPrevented)", "false");
    try fixture.expect(page.realm, "let wrong = []; at = 0; for (const r of results) { const e = make(); el.dispatchEvent(e); if (e.defaultPrevented) wrong.push(String(r)); } wrong.join() + at", "10");
}

test "evt657 r11: the look at what a handler returned is at what it is: nothing is converted, and no script runs for it" {
    var page = try fixture.Page.make();
    defer page.end();
    // An object that says true or false however it is asked, and says so.
    try fixture.ok(page.realm, library ++
        \\
        \\globalThis.telling = (answer) => new Proxy({
        \\  valueOf() { log.push('valueOf'); return answer; }, toString() { log.push('toString'); return String(answer); },
        \\  [Symbol.toPrimitive]() { log.push('toPrimitive'); return answer; },
        \\}, {
        \\  get(o, key) { log.push('get'); return Reflect.get(o, key); }, has(o, key) { log.push('has'); return Reflect.has(o, key); },
        \\  getPrototypeOf(o) { log.push('getPrototypeOf'); return Reflect.getPrototypeOf(o); },
        \\});
        \\'ok'
    );
    const says = "logged() + ' ' + ev.defaultPrevented";
    try both(&page, "el.onclick = () => telling(false);", "el", "make()", says, " false");
    try both(&page, "onerror = () => telling(true);", "window", "new ErrorEvent('error', { cancelable: true })", says, " false");
    // The one object that ToBoolean says is false.
    try both(&page, "el.onclick = () => document.all;", "el", "make()", "Boolean(document.all) + ' ' + ev.defaultPrevented", "false false");
}

test "evt657 r11: onbeforeunload returns text: it is converted, null cancels nothing, and false is the text 'false'" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++
        \\
        \\globalThis.leaving = () => { const e = document.createEvent('BeforeUnloadEvent'); e.initEvent('beforeunload', false, true); return e; };
        \\'ok'
    );
    const says = "logged() + ' ' + ev.defaultPrevented + ' [' + ev.returnValue + ']'";
    try both(&page, "onbeforeunload = () => false;", "window", "leaving()", says, " true [false]");
    try both(&page, "onbeforeunload = () => undefined;", "window", "leaving()", says, " false []");
    try both(&page, "onbeforeunload = () => null;", "window", "leaving()", says, " false []");
    try both(&page, "onbeforeunload = () => '';", "window", "leaving()", says, " true []");
    try both(&page, "onbeforeunload = () => ({ toString() { log.push('toString'); return 'stay'; } });", "window", "leaving()", says, "toString true [stay]");
    try both(&page, "onbeforeunload = () => ({ toString() { throw new RangeError('no text'); } });", "window", "leaving()", says, "reported RangeError false []");
    // An event of that name that is no BeforeUnloadEvent: its handler returns
    // text there too, never exactly false.
    try both(&page, "onbeforeunload = () => { log.push('called'); return false; };", "window", "make('beforeunload')", "logged() + ' ' + ev.defaultPrevented", "called false");
}

test "evt657 r11: an error event at a global calls its handler with five arguments, and exactly true cancels it" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ "globalThis.failing = () => new ErrorEvent('error', { cancelable: true, message: 'm', filename: 'f', lineno: 3, colno: 4, error: 5 }); 'ok'");
    try both(&page, "onerror = function () { log.push([this === window, ...arguments].join()); return true; };", "window", "failing()", "logged() + ' ' + ev.defaultPrevented", "true,m,f,3,4,5 true");
    try both(&page, "onerror = function () { log.push(arguments.length); return false; };", "window", "failing()", "logged() + ' ' + ev.defaultPrevented", "5 false");
    // Any other event of that name, and an error event anywhere else, is an
    // ordinary one.
    try both(&page, "onerror = function () { log.push(arguments.length); return false; };", "window", "make('error')", "logged() + ' ' + ev.defaultPrevented", "1 true");
    try both(&page, "el.onerror = function () { log.push(arguments.length); return true; };", "el", "failing()", "logged() + ' ' + ev.defaultPrevented", "1 false");
}

test "evt657 r11: every kind of function a handler can be is called as itself, and an object that is none is kept and not called" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ "'ok'");
    const frame = try page.frameRealm();
    try fixture.ok(frame, "globalThis.handler = function (e) { parentLog.push([this === target, e === parentEvent(), typeof event].join()); return false; }; 'ok'");
    const handler = try fixture.global(frame, "handler");
    defer @import("v8").ffi.v8_Global_Dispose(handler);
    try fixture.setGlobal(page.realm, "framed", handler);
    inline for (.{ "log", "el", "sent" }, .{ "parentLog", "target", "parentEvent" }) |ours, theirs| {
        try fixture.ok(page.realm, "globalThis.sent = () => ev; 'ok'");
        const value = try fixture.global(page.realm, ours);
        defer @import("v8").ffi.v8_Global_Dispose(value);
        try fixture.setGlobal(frame, theirs, value);
    }

    const says = "logged() + ' ' + ev.defaultPrevented";
    try both(&page, "el.onclick = (e) => { log.push(e === ev); return false; };", "el", "make()", says, "true true");
    try both(&page, "el.onclick = function (e) { log.push(this.tag, e === ev); return false; }.bind({ tag: 'bound' });", "el", "make()", says, "bound true true");
    try both(&page, "el.onclick = new Proxy(function (e) { return false; }, { apply(f, self, args) { log.push('proxy', self === el, args.length); return Reflect.apply(f, self, args); } });", "el", "make()", says, "proxy true 1 true");
    // Another realm's: that realm has the current event.
    try both(&page, "el.onclick = framed;", "el", "make()", says, "true,true,object true");
    // After a script function's call, a new value is asked about again.
    try both(&page, "el.onclick = (e) => { log.push('mine'); };", "el", "make()", says, "mine false");
    try both(&page, "el.onclick = framed;", "el", "make()", says, "true,true,object true");
    // Async and generator functions return objects.
    try both(&page, "el.onclick = async (e) => { log.push('async'); return false; };", "el", "make()", says, "async false");
    try both(&page, "el.onclick = function* () { return false; };", "el", "make()", says, " false");
    // A class cannot be called: its error is reported.
    try both(&page, "el.onclick = class Handler {};", "el", "make()", says, "reported TypeError false");
    // [LegacyTreatNonObjectAsNull]: kept, read back, and nothing called.
    try both(&page, "globalThis.object = { handleEvent() { log.push('called'); return false; } }; el.onclick = object;", "el", "make()", "(el.onclick === object) + ' ' + logged() + ev.defaultPrevented", "true false");
    try both(&page, "el.onclick = 7;", "el", "make()", "el.onclick + ' ' + logged() + ev.defaultPrevented", "null false");
}

test "evt657 r11: a handler can change, drop or replace itself while it runs, and what it throws is reported" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ "globalThis.churn = () => { TestUtils.gc(); let a; for (let i = 0; i < 300; i++) a = new Array(2000).fill(i); }; 'ok'");
    const says = "logged() + ' ' + (typeof el.onclick) + ' ' + ev.defaultPrevented";
    try both(&page, "el.onclick = function () { el.onclick = null; churn(); log.push('gone'); return false; }; globalThis.kept = el.onclick;", "el", "((el.onclick = kept), make())", says, "gone object true");
    try both(&page, "globalThis.first = function () { el.onclick = () => { log.push('second'); }; churn(); log.push('first'); return false; };", "el", "((el.onclick = first), make())", says, "first function true");
    // Its place among the listeners is where it was first set.
    try both(&page, "el.onclick = null; el.addEventListener('click', globalThis.before = () => log.push('before')); el.onclick = () => log.push('handler'); el.addEventListener('click', globalThis.after = () => log.push('after'));", "el", "make()", "logged()", "before handler after");
    try fixture.ok(page.realm, "el.removeEventListener('click', before); el.removeEventListener('click', after); 'ok'");
    try both(&page, "el.onclick = () => { throw new Error('thrown'); };", "el", "make()", says, "reported Error function false");
    // A content attribute's, compiled at its first event.
    try both(&page, "el.onclick = null;", "el", "(el.setAttribute('onclick', 'log.push(this === el, event === ev); return false'), make())", says, "true true function true");
    try both(&page, "", "el", "(el.setAttribute('onclick', 'syntax('), make())", "logged() + ' ' + el.onclick + ' ' + ev.defaultPrevented", "reported SyntaxError null false");
}

test "evt657 r11: with an isolated world open each world's handler is called with its own wrappers" {
    var page = try fixture.Page.make();
    defer page.end();
    const world = try page.world(1);
    try fixture.ok(page.realm, library ++ "el.onclick = function (e) { log.push('page', this === el, event === e); }; 'ok'");
    try fixture.ok(world, "globalThis.log = []; globalThis.logged = () => log.splice(0).join(' '); globalThis.el = document.body.lastChild; el.onclick = function (e) { log.push('world', this === el, e instanceof Event); return false; }; 'ok'");
    try fixture.expect(page.realm, "globalThis.ev = make(); el.dispatchEvent(ev); logged() + ' ' + ev.defaultPrevented", "page true true true");
    try fixture.expect(world, "logged()", "world true true");
    try fixture.ok(page.realm, "globalThis.ev = make(); 'ok'");
    _ = try fixture.fireFromNative(page.realm, "el", "ev");
    try fixture.expect(page.realm, "logged() + ' ' + ev.defaultPrevented", "page true true true");
    try fixture.expect(world, "logged()", "world true true");
}

//! Lane evt657 round 12 (GitHub #665, #657): a listener that is an object with
//! a handleEvent is called the short way a function is.
//!
//! A component library registers one object for each of its bindings and keeps
//! the function in it, so that a new function needs no new listener (Lit's
//! EventPart). WebIDL 3.12 "call a user object's operation" reads `handleEvent`
//! of the object at every call, and calls what it finds with the object as
//! `this`. That one read was the only difference from a function's call, and
//! the call cost twice as much: it asked for the object's realm each time,
//! made the operation's name into a string of the engine's, and gave every
//! value a handle of its own.
//!
//! The first test counts the short call (Debug builds: ReadPathCounts.
//! callback_known_calls) and the looks for the object's realm (DispatchCounts.
//! listener_realm_lookups). The others pin what the read at each call means,
//! whose realm the call is made in, and which callbacks go the general way.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const v8 = @import("v8");
const fixture = @import("evt657_page.zig");

const DispatchCounts = dom.event_listener_list.DispatchCounts;

const library =
    \\globalThis.log = [];
    \\globalThis.logged = () => log.splice(0).join(' ');
    \\globalThis.el = document.body.appendChild(document.createElement('div'));
    \\globalThis.ping = (init) => new Event('ping', init);
    \\onerror = (message, file, line, column, error) => { log.push('reported', error && error.name); return true; };
;

fn knownCalls(page: *fixture.Page) !u64 {
    if (comptime builtin.mode != .debug) return 0;
    return (try page.record()).read_path_counts.callback_known_calls;
}

/// `setup`, and the event `ping()`, as `ev`, dispatched at `el` by script;
/// then `setup` again, and another by the user agent: each leaves `expected`
/// in the log.
fn both(page: *fixture.Page, comptime setup: []const u8, expected: []const u8) !void {
    errdefer std.debug.print("listener: {s}\n", .{setup});
    try fixture.ok(page.realm, setup ++ "\n;'ok'");
    fixture.expect(page.realm, "globalThis.ev = ping(); el.dispatchEvent(ev); logged()", expected) catch |err| {
        std.debug.print("dispatched by script\n", .{});
        return err;
    };
    try fixture.ok(page.realm, setup ++ "\n;globalThis.ev = ping(); 'ok'");
    _ = try fixture.fireFromNative(page.realm, "el", "ev");
    fixture.expect(page.realm, "logged()", expected) catch |err| {
        std.debug.print("fired by the user agent\n", .{});
        return err;
    };
}

test "evt657 r12: an object listener script's dispatch reaches is called the short way, and its realm is asked once" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++
        \\
        \\globalThis.part = { handleEvent(e) { log.push([this === part, e === ev, arguments.length, e.currentTarget === el, event === e].join()); } };
        \\el.addEventListener('ping', part);
        \\'ok'
    );
    var known = try knownCalls(&page);
    try fixture.expect(page.realm, "globalThis.ev = ping(); el.dispatchEvent(ev); logged()", "true,true,1,true,true");
    if (comptime builtin.mode == .debug) try testing.expectEqual(known + 1, try knownCalls(&page));
    known = try knownCalls(&page);
    const lookups = DispatchCounts.read(page.browser, .listener_realm_lookups);
    try fixture.expect(page.realm, "el.dispatchEvent(ev); el.dispatchEvent(ev); logged()", "true,true,1,true,true true,true,1,true,true");
    if (comptime builtin.mode == .debug) {
        try testing.expectEqual(known + 2, try knownCalls(&page));
        try testing.expectEqual(lookups, DispatchCounts.read(page.browser, .listener_realm_lookups));
    }
    // An instance of a class, whose handleEvent is its prototype's, and an
    // array that has one.
    known = try knownCalls(&page);
    try fixture.expect(page.realm,
        \\el.removeEventListener('ping', part);
        \\class Part { #n = 0; handleEvent(e) { log.push('class' + ++this.#n); } }
        \\const list = Object.assign([1, 2], { handleEvent() { log.push('list' + this.length); } });
        \\el.addEventListener('ping', new Part());
        \\el.addEventListener('ping', list);
        \\el.dispatchEvent(ping()); el.dispatchEvent(ping()); logged()
    , "class1 list2 class2 list2");
    if (comptime builtin.mode == .debug) try testing.expectEqual(known + 4, try knownCalls(&page));
}

test "evt657 r12: handleEvent is read of the object at every call" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ "globalThis.part = { handleEvent() { log.push('first'); } }; el.addEventListener('ping', part); el.addEventListener('ping', () => log.push('next')); 'ok'");
    try both(&page, "part.handleEvent = () => log.push('second');", "second next");
    try both(&page, "part.handleEvent = function () { log.push(this === part); };", "true next");
    // Gone, and found on the prototype again.
    try both(&page, "delete part.handleEvent; Object.setPrototypeOf(part, { handleEvent() { log.push('inherited'); } });", "inherited next");
    // It is read once a call, before the call, and by itself.
    try both(&page,
        \\Object.defineProperty(part, 'handleEvent', { configurable: true, get() { log.push('get', this === part); return () => log.push('got'); } });
    , "get true got next");
    // What a getter does to the list: the call it is read for is made, the
    // walk goes on, and what was added is heard by the next event.
    try fixture.expect(page.realm,
        \\const target = document.createElement('div');
        \\const object = {}, late = () => log.push('late');
        \\Object.defineProperty(object, 'handleEvent', { get() {
        \\  log.push('get'); target.removeEventListener('ping', object); target.addEventListener('ping', late);
        \\  return () => log.push('got');
        \\} });
        \\target.addEventListener('ping', object);
        \\target.addEventListener('ping', () => log.push('next'));
        \\target.dispatchEvent(ping()); log.push('|'); target.dispatchEvent(ping()); logged()
    , "get got next | next late");
    // A callback that replaces it is heard at the next event.
    try both(&page, "Object.defineProperty(part, 'handleEvent', { configurable: true, writable: true, value() { log.push('old'); part.handleEvent = () => log.push('new'); } });", "old next");
    try fixture.expect(page.realm, "el.dispatchEvent(ping()); logged()", "new next");
}

test "evt657 r12: a handleEvent that throws as it is read, or is not a function, is reported, and the next listener runs" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ "globalThis.part = {}; el.addEventListener('ping', part); el.addEventListener('ping', () => log.push('next')); 'ok'");
    try both(&page, "", "reported TypeError next");
    try both(&page, "Object.defineProperty(part, 'handleEvent', { configurable: true, get() { log.push('get'); throw new RangeError('no'); } });", "get reported RangeError next");
    try both(&page, "Object.defineProperty(part, 'handleEvent', { configurable: true, get() { throw null; } });", "reported  next");
    inline for (.{ "undefined", "null", "1", "'handleEvent'", "{}", "Symbol('handleEvent')", "{ handleEvent() {} }" }) |value| {
        try both(&page, "Object.defineProperty(part, 'handleEvent', { configurable: true, value: " ++ value ++ " });", "reported TypeError next");
    }
    try both(&page, "Object.defineProperty(part, 'handleEvent', { configurable: true, value() { log.push('called'); throw new SyntaxError('no'); } });", "called reported SyntaxError next");
    // What is not a script's own function is called too: a bound one, a
    // proxy's, a built-in one.
    try both(&page, "Object.defineProperty(part, 'handleEvent', { configurable: true, value: function (n, e) { log.push('bound' + n, this === el, e === ev); }.bind(el, 7) });", "bound7 true true next");
    try both(&page, "Object.defineProperty(part, 'handleEvent', { configurable: true, value: new Proxy(() => {}, { apply(target, self, args) { log.push('apply', self === part, args.length); } }) });", "apply true 1 next");
    try both(&page, "Object.defineProperty(part, 'handleEvent', { configurable: true, value: Event.prototype.preventDefault });", "reported TypeError next");
}

test "evt657 r12: the call is made in the realm of the object, whoever added it" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(page.realm, library ++ "'ok'");
    try fixture.ok(frame,
        \\globalThis.log = [];
        \\onerror = (message, file, line, column, error) => { log.push('frame reported ' + (error instanceof TypeError)); return true; };
        \\globalThis.part = { handleEvent(e) { log.push('frame called ' + (this === part) + (event === e)); } };
        \\globalThis.add = (el) => el.addEventListener('ping', part);
        \\'ok'
    );
    inline for (.{ "part", "add" }) |name| {
        const value = try fixture.global(frame, name);
        defer v8.ffi.v8_Global_Dispose(value);
        try fixture.setGlobal(page.realm, if (comptime std.mem.eql(u8, name, "part")) "framed" else name, value);
    }
    // The page adds the frame's object, then the frame adds its own: `event`
    // is the frame's window's, and what is wrong is a TypeError of the frame's,
    // reported there. The frame's own is an object of its callback's realm:
    // both its calls are short ones.
    inline for (.{ "el.addEventListener('ping', framed);", "add(el);" }, .{ 0, 2 }) |adding, short| {
        try fixture.ok(page.realm, "el.remove(); el = document.body.appendChild(document.createElement('div')); " ++ adding ++ " 'ok'");
        const known = try knownCalls(&page);
        try fixture.expect(page.realm, "el.dispatchEvent(ping()); framed.saved = framed.handleEvent; framed.handleEvent = 1; el.dispatchEvent(ping()); framed.handleEvent = framed.saved; logged()", "");
        try fixture.expect(frame, "log.splice(0).join(', ')", "frame called truetrue, frame reported true");
        if (comptime builtin.mode == .debug) try testing.expectEqual(known + short, try knownCalls(&page));
    }
}

test "evt657 r12: a proxy, an object that is called itself and a platform object are called as they were" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ "globalThis.add = (callback) => { el.remove(); el = document.body.appendChild(document.createElement('div')); el.addEventListener('ping', callback); el.addEventListener('ping', () => log.push('next')); }; 'ok'");
    // What is added, what is heard, and how many short calls the script's
    // dispatch makes: one, of the function after it, and one more for a
    // function that has a handleEvent, which is called itself.
    const cases = [_]struct { []const u8, []const u8, u64 }{
        .{ "globalThis.proxy = new Proxy({ handleEvent() { log.push('through', this === proxy); } }, { get(o, key, self) { log.push(String(key), self === proxy); return o[key]; } }); add(proxy);", "handleEvent true through true next", 1 },
        .{ "globalThis.r = Proxy.revocable({ handleEvent() {} }, {}); add(r.proxy); r.revoke();", "reported TypeError next", 1 },
        .{ "globalThis.f = Object.assign(function () { log.push('itself', this === el); }, { handleEvent() { log.push('never'); } }); add(f);", "itself true next", 2 },
        .{ "globalThis.div = document.createElement('div'); div.handleEvent = function () { log.push('platform', this === div); }; add(div);", "platform true next", 1 },
        .{ "globalThis.handleEvent = function () { log.push('window', this === window); }; add(window);", "window true next", 1 },
    };
    inline for (cases) |case| {
        try fixture.ok(page.realm, case[0] ++ " 'ok'");
        const known = try knownCalls(&page);
        try both(&page, "", case[1]);
        if (comptime builtin.mode == .debug) try testing.expectEqual(known + case[2], try knownCalls(&page));
    }
}

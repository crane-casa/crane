//! Lane evt657 round 16 (GitHub #665): an event that the browser makes while a script runs - `el.click()`, a controller's
//! `abort` - goes to each listener by the short call, as the event that script dispatches itself does.
//!
//! The short call is handed the event as the wrapper it has, which its caller keeps through every collection. Script's own
//! dispatchEvent() passed that wrapper, and its frame keeps it. An event the browser made has no such frame, so its listeners
//! went the general way, which makes the wrapper, holds it for the algorithm that made the event, and does everything else a
//! call can need: 700 instructions more for the first listener. The hold is all of that which the event needs, and one is
//! enough: it is made before the dispatch's first listener.
//!
//! The first test counts the short calls (Debug builds: ReadPathCounts.callback_known_calls). The second has the event
//! collected for between its listeners, with nothing of script's holding it; the third sees that the hold ends with the call
//! that made the event; and the last has an isolated world, whose listeners are given wrappers of their own.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const fixture = @import("evt657_page.zig");

fn knownCalls(page: *fixture.Page) !u64 {
    if (comptime builtin.mode != .debug) return 0;
    return (try page.record()).read_path_counts.callback_known_calls;
}

/// `check(name)` is a listener that marks the event it is the first to see, by an own property and a WeakMap's entry, and
/// finds both on every later call; then it collects.
const library =
    \\globalThis.log = [];
    \\globalThis.logged = () => log.splice(0).join(' ');
    \\globalThis.marks = new WeakMap();
    \\globalThis.collect = () => {};
    \\globalThis.strict = true;
    \\globalThis.check = (name) => function (e) {
    \\  const first = e.mark === undefined && !marks.has(e);
    \\  if (first) { e.mark = 'own'; marks.set(e, 'known'); }
    \\  log.push(name + (first ? '*' : '') + (e.mark === 'own' && marks.get(e) === 'known' ? '' : '!') + (this === e.currentTarget ? '' : '?') + (strict && event !== e ? '#' : ''));
    \\  collect();
    \\};
;

const listeners =
    \\
    \\globalThis.el = document.body.appendChild(document.createElement('div'));
    \\el.addEventListener('click', check('a'));
    \\el.onclick = check('handler');
    \\el.addEventListener('click', { handleEvent: check('object') });
    \\el.addEventListener('click', check('b'), { once: true });
    \\document.addEventListener('click', check('document'), true);
    \\window.addEventListener('click', check('window'));
    \\globalThis.controller = new AbortController();
    \\controller.signal.addEventListener('abort', check('abort'));
    \\controller.signal.onabort = check('onabort');
    \\'ok'
;

test "evt657 r16: an event that the browser makes in a script's call goes to its listeners by the short call" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ listeners);
    var known = try knownCalls(&page);
    try fixture.expect(page.realm, "el.click(); logged()", "document* a handler object? b window");
    if (comptime builtin.mode == .debug) try testing.expectEqual(known + 6, try knownCalls(&page));
    known = try knownCalls(&page);
    try fixture.expect(page.realm, "el.click(); logged()", "document* a handler object? window");
    if (comptime builtin.mode == .debug) try testing.expectEqual(known + 5, try knownCalls(&page));
    // A target that is no node, whose wrapper is held as the event's is.
    known = try knownCalls(&page);
    try fixture.expect(page.realm, "controller.abort(); logged()", "abort* onabort");
    if (comptime builtin.mode == .debug) try testing.expectEqual(known + 2, try knownCalls(&page));
}

/// What a listener runs before it returns: nothing, a full collection, and as many young ones as six megabytes of arrays start.
const collections = [_]struct { []const u8, []const u8 }{
    .{ "none", "globalThis.collect = () => {}; 'ok'" },
    .{ "full", "globalThis.collect = () => { TestUtils.gc(); }; 'ok'" },
    .{ "young", "globalThis.collect = () => { let a; for (let i = 0; i < 3000; i++) a = new Array(2000).fill(i); }; 'ok'" },
};

test "evt657 r16: what the first listener puts on such an event is there for the last, whatever is collected between them" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ listeners);
    inline for (collections) |collection| {
        errdefer std.debug.print("collection: {s}\n", .{collection[0]});
        // The listener that is called once, in the first round.
        const once = if (comptime std.mem.eql(u8, collection[0], "none")) " b" else "";
        try fixture.ok(page.realm, collection[1]);
        try fixture.ok(page.realm, "el.addEventListener('click', check('c'), { once: true }); globalThis.controller = new AbortController(); for (const n of [1, 2, 3]) controller.signal.addEventListener('abort', check('s' + n)); logged(); 'ok'");
        // The click of a listener's own, in the middle of another.
        try fixture.ok(page.realm, "document.body.addEventListener('click', function (e) { if (e.target === el) document.body.click(); }, { once: true }); 'ok'");
        try fixture.expect(page.realm, "el.click(); logged()", "document* a handler object?" ++ once ++ " c document* window window");
        try fixture.expect(page.realm, "controller.abort({}); logged()", "s1* s2 s3");
    }
}

test "evt657 r16: such an event is let go when the call that made it returns" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++ listeners);
    try fixture.ok(page.realm,
        \\globalThis.refs = [];
        \\el.addEventListener('click', (e) => refs.push(new WeakRef(e)));
        \\controller.signal.addEventListener('abort', (e) => refs.push(new WeakRef(e)));
        \\for (let i = 0; i < 5; i++) el.click();
        \\controller.abort();
        \\'ok'
    );
    try fixture.ok(page.realm, "TestUtils.gc(); TestUtils.gc(); 'ok'");
    try fixture.expect(page.realm, "String([refs.length, refs.filter((r) => r.deref()).length])", "6,0");
}

test "evt657 r16: a world's listeners hear such an event with that world's wrapper of it" {
    var page = try fixture.Page.make();
    defer page.end();
    const world = try page.world(1);
    try fixture.ok(page.realm, library ++ listeners);
    try fixture.ok(world, library ++
        \\
        \\globalThis.el = document.body.lastChild;
        \\globalThis.strict = false;
        \\for (const name of ['w', 'x']) el.addEventListener('click', check(name));
        \\'ok'
    );
    try fixture.ok(page.realm, "el.addEventListener('click', check('late')); 'ok'");
    inline for (collections) |collection| {
        errdefer std.debug.print("collection: {s}\n", .{collection[0]});
        // The listener that is called once, in the first round.
        const once = if (comptime std.mem.eql(u8, collection[0], "none")) " b" else "";
        try fixture.ok(page.realm, collection[1]);
        try fixture.ok(world, collection[1]);
        try fixture.ok(page.realm, "logged(); 'ok'");
        try fixture.expect(page.realm, "el.click(); logged()", "document* a handler object?" ++ once ++ " late window");
        try fixture.expect(world, "logged()", "w* x");
        // The world's script asks for the click.
        try fixture.expect(world, "el.click(); logged()", "w* x");
        try fixture.expect(page.realm, "logged()", "document* a handler object? late window");
    }
}

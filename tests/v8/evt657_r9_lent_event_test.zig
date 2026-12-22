//! Lane evt657 round 9 (GitHub #657): the event a script dispatches goes to
//! each listener as the wrapper it has.
//!
//! `dispatchEvent(ev)` is a call whose argument V8 keeps in the caller's
//! frame until it returns, so the dispatch makes no hold of the event's
//! wrapper and looks none up (engine.CallbackInterface.arguments_rooted). An
//! event the user agent fires has no such frame, and one that an isolated
//! world's script dispatches is kept there by that world's wrapper only: both
//! keep the hold they had.
//!
//! What a hold was for must stay (GitHub #604): a collection between two
//! listeners takes neither the event's own properties, nor its place in a
//! WeakMap, nor its detail, with nothing of script's holding the event. An
//! event's wrapper is held by a weak handle (Event has an own property from
//! birth, isTrusted), which a young collection takes as well as a full one.
//!
//! And an isolated world open in the page - every page an automation client
//! drives has one - changes nothing for the page's own listeners: they are
//! called the same short way, with the page's wrappers, and the world's with
//! the world's.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

/// The listener calls that passed their event as the wrapper it has, and
/// those of a known script function: Debug builds' counts.
const Calls = struct {
    lent: u64 = 0,
    script_functions: u64 = 0,

    fn read(page: *fixture.Page) !Calls {
        if (comptime builtin.mode != .debug) return .{};
        const counts = (try page.record()).read_path_counts;
        return .{ .lent = counts.callback_arguments_lent, .script_functions = counts.callback_script_functions };
    }

    fn expectSince(before: Calls, page: *fixture.Page, lent: u64, script_functions: u64) !void {
        if (comptime builtin.mode != .debug) return;
        const now = try Calls.read(page);
        try testing.expectEqual(Calls{ .lent = lent, .script_functions = script_functions }, Calls{ .lent = now.lent - before.lent, .script_functions = now.script_functions - before.script_functions });
    }
};

/// `check(name)` is a listener that marks the event it is the first to see -
/// an own property, and a WeakMap's entry - and checks both, and its detail,
/// on every later call; then it collects.
const library =
    \\globalThis.log = [];
    \\globalThis.marks = new WeakMap();
    \\globalThis.collect = () => {};
    \\globalThis.check = (name) => function (e) {
    \\  const first = e.mark === undefined && !marks.has(e);
    \\  if (first) { e.mark = 'own'; marks.set(e, 'known'); }
    \\  const whole = e.mark === 'own' && marks.get(e) === 'known' && (!(e instanceof CustomEvent) || e.detail.mark === 'detail');
    \\  log.push(name + (first ? '*' : '') + (whole ? '' : '!'));
    \\  globalThis.ev = undefined;
    \\  collect();
    \\};
    \\globalThis.make = (type) => new CustomEvent(type, { bubbles: true, detail: { mark: 'detail' } });
    \\globalThis.logged = () => log.splice(0).join(' ');
;

const Collection = struct { name: []const u8, source: []const u8, young: bool = false };

/// What a listener runs before it returns: nothing, a full collection, and as
/// many young ones as six megabytes of new arrays start.
const collections = [_]Collection{
    .{ .name = "none", .source = "globalThis.collect = () => {}; 'ok'" },
    .{ .name = "full", .source = "globalThis.collect = () => { TestUtils.gc(); }; 'ok'" },
    .{ .name = "young", .source = "globalThis.collect = () => { let a; for (let i = 0; i < 3000; i++) a = new Array(2000).fill(i); }; 'ok'", .young = true },
};

fn minorCollections(page: *fixture.Page) u64 {
    return @intCast(ffi.v8_Debug_MinorGCCount(@ptrCast(@alignCast(page.agent))));
}

test "evt657 r9: an event script dispatches is handed to each listener as the wrapper it has" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++
        \\
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\for (const name of ['a', 'b', 'c']) el.addEventListener('ping', check(name));
        \\document.addEventListener('ping', check('document'), true);
        \\'ok'
    );
    const before: Calls = try .read(&page);
    try fixture.expect(page.realm, "el.dispatchEvent(make('ping')); logged()", "document* a b c");
    try fixture.expect(page.realm, "const again = make('ping'); el.dispatchEvent(again); el.dispatchEvent(again); logged()", "document* a b c document a b c");
    try before.expectSince(&page, 12, 12);
}

test "evt657 r9: an event only its dispatch holds keeps what script put on it through every collection between listeners" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, library ++
        \\
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\for (const name of ['a', 'b', 'c']) el.addEventListener('ping', check(name));
        \\el.addEventListener('click', check('a'));
        \\el.onclick = check('handler');
        \\el.addEventListener('click', check('b'));
        \\document.body.addEventListener('click', check('body'));
        \\'ok'
    );
    for (collections) |collection| {
        try fixture.ok(page.realm, collection.source);
        errdefer std.debug.print("collection: {s}\n", .{collection.name});
        const before = minorCollections(&page);
        // Script's dispatch: the argument is all that holds the event.
        try fixture.expect(page.realm, "el.dispatchEvent(make('ping')); logged()", "a* b c");
        try fixture.expect(page.realm, "el.dispatchEvent(make('click')); logged()", "a* handler b body");
        // The user agent's: the first listener drops the last reference.
        try fixture.ok(page.realm, "globalThis.ev = make('ping'); 'ok'");
        try testing.expect(try fixture.fireFromNative(page.realm, "el", "ev"));
        try fixture.expect(page.realm, "logged()", "a* b c");
        try fixture.ok(page.realm, "globalThis.ev = make('click'); 'ok'");
        try testing.expect(try fixture.fireFromNative(page.realm, "el", "ev"));
        try fixture.expect(page.realm, "logged()", "a* handler b body");
        if (collection.young) try testing.expect(minorCollections(&page) > before);
    }
}

test "evt657 r9: with an isolated world open the page's listeners are called the same short way, and each world's with its own wrappers" {
    var page = try fixture.Page.make();
    defer page.end();
    const world = try page.world(1);
    try fixture.ok(page.realm, library ++
        \\
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\el.addEventListener('ping', check('a'));
        \\'ok'
    );
    try fixture.ok(world, library ++
        \\
        \\globalThis.el = document.body.lastChild;
        \\el.addEventListener('ping', check('w'));
        \\el.addEventListener('ping', check('x'));
        \\'ok'
    );
    try fixture.ok(page.realm, "for (const name of ['b', 'c']) el.addEventListener('ping', check(name)); 'ok'");
    for (collections) |collection| {
        errdefer std.debug.print("collection: {s}\n", .{collection.name});
        try fixture.ok(page.realm, collection.source);
        try fixture.ok(world, collection.source);
        // The page's script dispatches: its three listeners get the event it
        // passed, and the world's two the world's wrapper of it.
        const before: Calls = try .read(&page);
        try fixture.expect(page.realm, "el.dispatchEvent(make('ping')); logged()", "a* b c");
        try before.expectSince(&page, 3, 3);
        try fixture.expect(world, "logged()", "w* x");
        // The world's script dispatches: its frame keeps its own wrapper of
        // the event, and nothing but the dispatch the page's.
        try fixture.expect(world, "el.dispatchEvent(make('ping')); logged()", "w* x");
        try fixture.expect(page.realm, "logged()", "a* b c");
        // The user agent's.
        try fixture.ok(page.realm, "globalThis.ev = make('ping'); 'ok'");
        try testing.expect(try fixture.fireFromNative(page.realm, "el", "ev"));
        try fixture.expect(page.realm, "logged()", "a* b c");
        try fixture.expect(world, "logged()", "w* x");
    }
}

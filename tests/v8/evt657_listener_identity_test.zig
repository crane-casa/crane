//! Lane evt657 (GitHub #657): an event listener is found by its callback -
//! DOM "event listener whose ... callback is callback" - and a callback
//! interface value is always an object (WebIDL 3.2.16: the binding converts
//! nothing else), whose SameValue is identity. engine.sameValue's object arm
//! answers two handles that hold objects by the identity of what they hold:
//! one call, no realm entered, no handle made - where it entered the realm,
//! copied both handles and asked their types one Is* call at a time: 3,080
//! instructions a comparison, linux-2, main 081f928ea. Anything that is not
//! two objects takes the generic path, unchanged.
//!
//! The arm only skips work, so the tests count that it engaged and that a
//! value that is no object never reaches it (docs/lessons/testing-a-fast-
//! reject-that-only-skips-work-needs-a-test-that-it-engaged.md):
//! ReadPathCounts.object_identity_compares, Debug builds'.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

fn identityCompares(page: *fixture.Page) !u64 {
    return (try page.record()).read_path_counts.object_identity_compares;
}

test "evt657: the same callback added twice is one listener, and removed by its identity" {
    var page = try fixture.Page.make();
    defer page.end();
    const before = if (builtin.mode == .debug) try identityCompares(&page) else 0;
    try fixture.expect(page.realm,
        \\const log = [];
        \\const el = document.body.appendChild(document.createElement('div'));
        \\const f = () => log.push('f');
        \\const g = () => log.push('g');
        \\const handler = { handleEvent() { log.push('h'); } };
        \\el.addEventListener('ping', f);
        \\el.addEventListener('ping', f);
        \\el.addEventListener('ping', f, true);
        \\el.addEventListener('ping', g);
        \\el.addEventListener('ping', handler);
        \\el.addEventListener('ping', handler);
        \\el.dispatchEvent(new Event('ping'));
        \\log.push('|');
        \\el.removeEventListener('ping', f);
        \\el.removeEventListener('ping', () => log.push('f'));
        \\el.removeEventListener('ping', { handleEvent() {} });
        \\el.dispatchEvent(new Event('ping'));
        \\log.push('|');
        \\el.removeEventListener('ping', f, true);
        \\el.removeEventListener('ping', handler);
        \\el.dispatchEvent(new Event('ping'));
        \\log.join(' ')
    , "f f g h | f g h | g");
    if (builtin.mode == .debug) try testing.expect(try identityCompares(&page) > before);
}

test "evt657: a listener is found by identity whichever hold keeps it - a node's, an EventTarget's own, a Window's" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const log = [];
        \\const targets = [document.body.appendChild(document.createElement('div')), new EventTarget(), window, document];
        \\const f = () => log.push('f');
        \\for (const t of targets) { t.addEventListener('ping', f); t.addEventListener('ping', f); }
        \\for (const t of targets) t.dispatchEvent(new Event('ping'));
        \\log.push('|');
        \\for (const t of targets) t.removeEventListener('ping', f);
        \\for (const t of targets) t.dispatchEvent(new Event('ping'));
        \\log.join(' ')
    , "f f f f |");
}

test "evt657: a listener of another realm is found by identity too" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(frame, "globalThis.frameListener = function () { globalThis.calls = (globalThis.calls || 0) + 1; }; 'ok'");
    const listener = try fixture.global(frame, "frameListener");
    defer ffi.v8_Global_Dispose(listener);
    try fixture.setGlobal(page.realm, "frameListener", listener);
    try fixture.expect(page.realm,
        \\const el = document.body.appendChild(document.createElement('div'));
        \\el.addEventListener('ping', frameListener);
        \\el.addEventListener('ping', frameListener);
        \\el.dispatchEvent(new Event('ping'));
        \\el.removeEventListener('ping', frameListener);
        \\el.dispatchEvent(new Event('ping'));
        \\'ok'
    , "ok");
    try fixture.expect(frame, "String(calls)", "1");
}

/// engine.sameValue of `globalThis[a]` and `globalThis[b]` in the page, and
/// the identity compares it made.
fn sameValue(page: *fixture.Page, a: []const u8, b: []const u8) !struct { same: bool, identity: u64 } {
    const x = try fixture.global(page.realm, a);
    defer ffi.v8_Global_Dispose(x);
    const y = try fixture.global(page.realm, b);
    defer ffi.v8_Global_Dispose(y);
    const before = if (builtin.mode == .debug) try identityCompares(page) else 0;
    const same = engine.sameValue(page.realm, runtime.JSValue.fromHandle(@ptrCast(x)), runtime.JSValue.fromHandle(@ptrCast(y)));
    const after = if (builtin.mode == .debug) try identityCompares(page) else 0;
    return .{ .same = same, .identity = after - before };
}

test "evt657: engine.sameValue answers two objects by identity, and anything else as SameValue does, never by the object arm" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.o1 = {}; globalThis.o2 = o1; globalThis.o3 = {};
        \\globalThis.fn1 = () => 1; globalThis.fn2 = fn1;
        \\globalThis.s1 = 'ev' + String(657); globalThis.s2 = 'evt'.slice(0, 2) + '657';
        \\globalThis.n1 = 1.5; globalThis.n2 = 3 / 2;
        \\globalThis.nan1 = NaN; globalThis.nan2 = 0 / 0;
        \\globalThis.pz = 0; globalThis.nz = -0;
        \\globalThis.b1 = 10n ** 20n; globalThis.b2 = 10n ** 20n;
        \\globalThis.y1 = Symbol('x'); globalThis.y2 = y1; globalThis.y3 = Symbol('x');
        \\globalThis.u = undefined; globalThis.nl = null;
        \\'ok'
    );
    const Case = struct { a: []const u8, b: []const u8, same: bool, object: bool };
    const cases = [_]Case{
        .{ .a = "o1", .b = "o2", .same = true, .object = true },
        .{ .a = "o1", .b = "o3", .same = false, .object = true },
        .{ .a = "fn1", .b = "fn2", .same = true, .object = true },
        .{ .a = "fn1", .b = "o1", .same = false, .object = true },
        .{ .a = "s1", .b = "s2", .same = true, .object = false },
        .{ .a = "n1", .b = "n2", .same = true, .object = false },
        .{ .a = "nan1", .b = "nan2", .same = true, .object = false },
        .{ .a = "pz", .b = "nz", .same = false, .object = false },
        .{ .a = "b1", .b = "b2", .same = true, .object = false },
        .{ .a = "y1", .b = "y2", .same = true, .object = false },
        .{ .a = "y1", .b = "y3", .same = false, .object = false },
        .{ .a = "u", .b = "nl", .same = false, .object = false },
        .{ .a = "o1", .b = "s1", .same = false, .object = false },
        .{ .a = "s1", .b = "o1", .same = false, .object = false },
    };
    for (cases) |case| {
        const got = try sameValue(&page, case.a, case.b);
        testing.expectEqual(case.same, got.same) catch |err| {
            std.debug.print("sameValue({s}, {s})\n", .{ case.a, case.b });
            return err;
        };
        if (builtin.mode == .debug) testing.expectEqual(@as(u64, if (case.object) 1 else 0), got.identity) catch |err| {
            std.debug.print("identity compares of ({s}, {s})\n", .{ case.a, case.b });
            return err;
        };
    }
}

//! Lane evt657 round 4b (GitHub #657, #665; [ruling evt657-21] B): a listener
//! known to be a script function is called with nothing about it asked again,
//! and a call made below other script leaves out what only the outermost one
//! owes - the backup incumbent no one can see, and "clean up after running
//! script" (protocol_callbacks.invokeDirectIn,
//! v8_Callback_CallScriptFunction). What must stay: microtask checkpoints
//! between the listeners of a dispatch no script asked for, and only there;
//! `this`, the event and the current event; an exception reported at every
//! call; a class constructor's TypeError. (The incumbent a bound postMessage
//! has: tests/html/evt657_r4_activity_test.zig.)

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const fixture = @import("evt657_page.zig");

const Calls = struct {
    script_functions: u64 = 0,
    clean_ups_skipped: u64 = 0,

    fn of(page: *fixture.Page) !Calls {
        if (comptime builtin.mode != .debug) return .{};
        const counts = &(try page.record()).read_path_counts;
        return .{ .script_functions = counts.callback_script_functions, .clean_ups_skipped = counts.callback_clean_ups_skipped };
    }
};

test "evt657 r4: a script listener dispatched from script is called as a known script function, and cleans up nothing" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\globalThis.log = [];
        \\el.addEventListener('ping', function (e) { log.push(this === el && e.currentTarget === el && window.event === e); });
        \\el.addEventListener('ping', () => { log.push('b'); });
        \\el.dispatchEvent(new Event('ping'));
        \\'ok'
    );
    const before = try Calls.of(&page);
    try fixture.expect(page.realm, "log.length = 0; for (let i = 0; i < 5; i++) el.dispatchEvent(new Event('ping')); log.join('')", "truebtruebtruebtruebtrueb");
    const after = try Calls.of(&page);
    if (builtin.mode == .debug) {
        try testing.expectEqual(before.script_functions + 10, after.script_functions);
        try testing.expectEqual(before.clean_ups_skipped + 10, after.clean_ups_skipped);
    }
}

test "evt657 r4: a dispatch no script asked for performs a checkpoint after each listener, one script asked for performs none" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\globalThis.log = [];
        \\for (const k of ['a', 'b', 'c']) el.addEventListener('ping', () => { log.push(k); queueMicrotask(() => log.push('m' + k)); });
        \\globalThis.ev = new Event('ping');
        \\'ok'
    );
    // The first dispatch finds what each listener is, the later ones know.
    for (0..3) |_| {
        const before = try Calls.of(&page);
        try testing.expect(try fixture.fireFromNative(page.realm, "el", "ev"));
        const after = try Calls.of(&page);
        // The listeners' own clean ups ran; their microtasks' callbacks, in
        // the checkpoint, owe none.
        if (builtin.mode == .debug) try testing.expectEqual(before.clean_ups_skipped + 3, after.clean_ups_skipped);
        try fixture.expect(page.realm, "log.splice(0).join(' ')", "a ma b mb c mc");
    }
    try fixture.expect(page.realm, "el.dispatchEvent(ev); el.dispatchEvent(ev); log.join(' ')", "a b c a b c");
    try fixture.expect(page.realm, "log.join(' ')", "a b c a b c ma mb mc ma mb mc");
}

test "evt657 r4: a script function that is not a plain function call - async, a generator, a class - does what it did at its first call" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\globalThis.log = [];
        \\globalThis.errors = [];
        \\addEventListener('error', (e) => { errors.push(e.error && e.error.constructor.name); e.preventDefault(); });
        \\el.addEventListener('ping', async (e) => { log.push('async'); await 0; log.push('after'); });
        \\el.addEventListener('ping', function* () { log.push('never'); });
        \\el.addEventListener('ping', class { constructor() { log.push('never'); } });
        \\el.addEventListener('ping', () => { throw new RangeError('x'); });
        \\el.addEventListener('ping', () => { log.push('last'); });
        \\'ok'
    );
    for (0..3) |_| {
        try fixture.expect(page.realm, "log.length = errors.length = 0; el.dispatchEvent(new Event('ping')); log.join(' ') + '|' + errors.join(' ')", "async last|TypeError RangeError");
        try fixture.expect(page.realm, "log.join(' ')", "async last after");
    }
}

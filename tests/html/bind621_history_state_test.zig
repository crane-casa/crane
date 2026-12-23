//! Lane bind621 (GitHub #621): `history.state` is the value the History holds for its entry, answered from the object once it was read. Each
//! read looked for it behind a private property of the wrapper and made a handle of it: 2,727 instructions, where Chrome 160 takes 1,024.
//!
//! - a second read is answered outside the DOM-algorithm bracket, and is the same value;
//! - pushState(), replaceState() and a traversal each make it anew;
//! - it is held by the History alone: it lives as long as a page can ask for it, and a state that closes over its window goes with it.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

test "a second read of history.state is answered from the history" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (.{
        .{ "history.replaceState(null, ''); globalThis.want = history.state; want === null ? 'ok' : 'no null'", "if (history.state === null) k++;" },
        .{ "history.pushState({ page: 2 }, ''); globalThis.want = history.state; want.page === 2 ? 'ok' : 'another'", "if (history.state === want && history.state.page === 2) k++;" },
        .{ "history.replaceState('a text', ''); history.state === 'a text' ? 'ok' : 'another'", "if (history.state === 'a text') k++;" },
        .{ "history.replaceState(7, ''); history.state === 7 ? 'ok' : 'another'", "if (history.state === 7) k++;" },
    }) |case| {
        errdefer std.debug.print("call: {s}\n", .{case[1]});
        try fixture.expectOk(case[0]);
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(case[1]));
        try testing.expect(try fixture.counter("direct_member_calls") >= direct + 100);
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

test "history.state is the current entry's, one value for each, after every change and every collection" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.bad = []; globalThis.is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + JSON.stringify(got) + ', not ' + JSON.stringify(want)); };
        \\is('at first', history.state, null);
        \\const given = { list: [1, 2], at: new Date(5) }; history.pushState(given, ''); globalThis.first = history.state;
        \\is('a copy', first === given, false); is('its list', first.list.join(), '1,2'); is('its date', first.at.getTime(), 5); is('read again', history.state, first);
        \\history.replaceState({ n: 1 }, '', '?a'); is('replaced', history.state.n, 1); is('another value', history.state === first, false);
        \\history.pushState(undefined, '', '#b'); is('undefined', history.state, undefined); history.pushState(null, '', '#c'); is('null', history.state, null);
        \\location.hash = '#d'; is('of a fragment', history.state, null);
        \\try { history.pushState(() => 1, ''); bad.push('a function was cloned'); } catch (e) { is('a function', e.name, 'DataCloneError'); } is('after the throw', history.state, null);
        \\history.replaceState({ big: 'x'.repeat(100), self: window.name }, ''); globalThis.kept = history.state; bad.length ? bad.join('\n') : 'ok'
    );
    try fixture.collect();
    try fixture.collect();
    try fixture.expectOk("is('after a collection', history.state, kept); is('its text', history.state.big.length, 100); kept = null; bad.length ? bad.join('\\n') : 'ok'");
    // Nothing but the history holds it now.
    try fixture.collect();
    try fixture.expectOk("is('held by the history', history.state.big.length, 100); bad.length ? bad.join('\\n') : 'ok'");
    // A state that nobody reads, in a frame that goes.
    try fixture.expectOk("const frame = document.body.appendChild(document.createElement('iframe')), w = frame.contentWindow; w.history.replaceState({ n: 2 }, ''); is('of a frame', w.history.state.n, 2); const theirs = w.history; frame.remove(); let said = 'nothing'; try { theirs.state; } catch (e) { said = e.name; } is('of one that is gone', said, 'SecurityError'); bad.length ? bad.join('\\n') : 'ok'");
}

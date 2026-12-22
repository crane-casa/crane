//! Lane evt657 round 4c (GitHub #657): a listener's `this` is the wrapper its
//! node has, passed as it is - the running dispatch is a root of the agent's
//! collector that keeps its path's wrappers (dom.event_dispatch.
//! ActiveDispatch), so the call takes no hold of its own
//! (engine.CallbackInterface.this_rooted). Without that root a collection
//! between two listeners took a wrapper with what script keeps on it (GitHub
//! #604: tests/html/wedge1_handoff_roots_test.zig, lk1_dispatch_path_holds_
//! test.zig, which walk real pages the same way): each listener here checks
//! the mark its node's wrapper carries, after a full collection and after
//! young ones, with nothing of script holding the tree.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

fn lent(page: *fixture.Page) !u64 {
    if (comptime builtin.mode == .debug) return (try page.record()).read_path_counts.callback_receivers_lent;
    return 0;
}

/// Three nodes, two listeners each (capture and bubble), which check `this`
/// and collect; `globalThis.leaf` is the innermost.
const tree =
    \\globalThis.log = [];
    \\globalThis.collect = () => {};
    \\(() => {
    \\  let node = null;
    \\  for (const name of ['a', 'b', 'c']) {
    \\    const next = document.createElement('div');
    \\    if (node) node.appendChild(next);
    \\    node = next;
    \\    node.mark = name;
    \\    const check = function (e) {
    \\      if (e.mark === undefined) e.mark = 'the event';
    \\      log.push(this.mark + (this === e.currentTarget && e.mark === 'the event' ? '' : '!'));
    \\      globalThis.leaf = undefined;
    \\      collect();
    \\    };
    \\    node.addEventListener('ping', check, true);
    \\    node.addEventListener('ping', check);
    \\  }
    \\  globalThis.leaf = node;
    \\})();
    \\'ok'
;

test "evt657 r4: a listener's node is handed over as the wrapper it has, from its first listener on" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, tree);
    // The first dispatch finds what each listener is.
    try fixture.expect(page.realm, "globalThis.el = leaf; el.dispatchEvent(new Event('ping', { bubbles: true })); log.splice(0).join(' ')", "a b c c b a");
    const before = try lent(&page);
    try fixture.expect(page.realm, "el.dispatchEvent(new Event('ping', { bubbles: true })); log.splice(0).join(' ')", "a b c c b a");
    if (builtin.mode == .debug) try testing.expectEqual(before + 6, try lent(&page));
}

test "evt657 r4: a path only its dispatch holds keeps its wrappers through full and young collections between listeners" {
    var page = try fixture.Page.make();
    defer page.end();
    for ([_][]const u8{
        "globalThis.collect = () => { TestUtils.gc(); }; 'ok'",
        "globalThis.collect = () => { let a; for (let i = 0; i < 3000; i++) a = new Array(2000).fill(i); }; 'ok'",
    }) |collect| {
        try fixture.ok(page.realm, tree);
        // Twice over the same tree, so that the second dispatch calls known
        // script functions.
        try fixture.expect(page.realm, "globalThis.kept = leaf; kept.dispatchEvent(new Event('ping', { bubbles: true })); log.splice(0).join(' ')", "a b c c b a");
        try fixture.ok(page.realm, collect);
        try fixture.ok(page.realm, "globalThis.ev = new Event('ping', { bubbles: true }); globalThis.leaf = kept; kept = undefined; 'ok'");
        const before = ffi.v8_Debug_MinorGCCount(@ptrCast(@alignCast(page.agent)));
        // Fired from native code: no script frame holds the tree or the event.
        try testing.expect(try fixture.fireFromNative(page.realm, "leaf", "ev"));
        if (std.mem.indexOf(u8, collect, "TestUtils") == null) {
            try testing.expect(ffi.v8_Debug_MinorGCCount(@ptrCast(@alignCast(page.agent))) > before);
        }
        try fixture.expect(page.realm, "log.splice(0).join(' ')", "a b c c b a");
    }
}

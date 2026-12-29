//! GitHub #1545: lists of a node that came out of a frame, asked for when the frame has gone.
//!
//! A platform object has one wrapper, made in its own realm, whichever realm reads it first. A node that a page takes out of a frame's
//! document keeps the realm that it was made in, and so has what the browser makes for it: a list that a search found, a mutation's
//! record, an event that the browser fires at it. When the frame has gone and the collector has taken its realm, the page's stands in: the
//! wrapper's record is in the page's cache, and the object named a realm that has ended. (A node has its document's realm since, from the first
//! time that a script asks for it: GitHub #2215.)
//!
//! A dead object leaves its storage with a realm, for the next one of its interface there (runtime.DeadObjects), and a realm's end gives that
//! back to the heap. What was kept for a realm that had ended had no end any more, once the page had dropped objects of its own and kept
//! theirs: it was still there when the tab was closed, which stopped the browser with every page in it. What such an object leaves goes to
//! the heap.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;

/// Garbage of the engine's own for several young collections. They let go of a node's wrapper that nobody has changed.
const young = "{ let last = []; for (let i = 0; i < 2000000; i++) last = [last.length, i]; }";

fn listsOfAMovedNode() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\{
        \\  const f = document.body.appendChild(document.createElement('iframe')), d = f.contentDocument;
        \\  const moved = d.createElement('div'); moved.id = 'moved'; moved.innerHTML = '<b>1</b><b>2</b>';
        \\  document.body.appendChild(moved);
        \\  globalThis.leave = () => { f.remove(); leave = null; };
        \\}
    );
    const frames = (try page.node("document.getElementById('moved')")).instance().ctx;
    try page.run("leave()");
    const node = moved: {
        // counted wait: a round lets go of the wrapper, finds the frame's realm dead and runs the task that ends it.
        for (0..8) |_| {
            try page.run(young);
            try page.collect();
            _ = try page.browser.runEventLoopBlocking(20);
            const instance = (try page.node("document.getElementById('moved')")).instance();
            if (frames.engineGone() and frames.getV8WrapperCacheStorage() == null) break :moved instance;
        }
        return error.TheFramesRealmStands;
    };
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    try testing.expect(frames != realm);
    try testing.expectEqual(realm, node.ctx);
    const queue = (page.browser.event_loop orelse return error.NoEventLoop).deferred_teardown orelse return error.NoQueue;
    for (0..3) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try page.run("{ let n = 0; for (let i = 0; i < 300; i++) n += moved.querySelectorAll('b').length; if (n !== 600) throw new Error(n); }");
        try page.run(young);
        try page.collect();
        // What waits for the next objects waits with the page's realm.
        var at = queue.dead_objects.first;
        while (at) |objects| : (at = objects.next) {
            errdefer std.debug.print("storage waits with a realm that has ended\n", .{});
            try testing.expectEqual(realm, objects.realm);
        }
        // Lists of the page's own, whose storage is the page's to keep and to give back.
        try page.run("for (let i = 0; i < 2000; i++) document.querySelectorAll('b').length;");
        try page.run(young);
        try page.collect();
        try testing.expect(queue.dead_objects.first != null and queue.dead_objects.first.?.next == null);
        try testing.expectEqual(realm, queue.dead_objects.first.?.realm);
    }
    // (And the Browser's end finds nothing that is left.)
}

test "node650: lists of a node that came out of a frame which is gone leave nothing that waits for the frame's realm (GitHub #1545)" {
    try h.onFreshThread(listsOfAMovedNode);
}

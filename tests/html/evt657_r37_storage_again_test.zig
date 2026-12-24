//! Lane evt657 round 37 (GitHub #947): what a page makes for one click and drops asks the heap for next to nothing.
//!
//! A dead element leaves its storage with its document, for the next one (dom.prepared_elements), and a dead event with its realm
//! (runtime.DeadObjects). An element that was sent an event went to the heap all the same, a hundred thousand of them one by one:
//! the event is the last to have it, and events end after the wrappers' references.
//!
//! The test makes and drops as a page does, in one long loop with the collections that V8 thinks of itself, and counts the pairs of
//! blocks that the heap was asked for.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;

const round_size = 60_000;

const Made = struct { what: []const u8, make: []const u8, objects: usize };

const made = [_]Made{
    .{ .what = "an element", .make = "document.createElement('div');", .objects = 1 },
    .{ .what = "an element that is given a listener", .make = "document.createElement('div').addEventListener('click', f);", .objects = 1 },
    .{ .what = "an element that is sent an event nobody hears", .make = "document.createElement('div').dispatchEvent(new Event('ping'));", .objects = 2 },
    .{ .what = "an element that is sent an event it hears", .make = "const e = document.createElement('div'); e.addEventListener('ping', f); e.dispatchEvent(new Event('ping'));", .objects = 2 },
    .{ .what = "an element that is clicked, and hears it", .make = "const e = document.createElement('div'); e.addEventListener('click', f); e.click();", .objects = 2 },
};

fn askedOfTheHeap() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.f = () => {};");
    var failed = false;
    for (made) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "(function () {{ for (let i = 0; i < {d}; i++) {{ {s} }} }})();", .{ round_size, case.make });
        defer testing.allocator.free(source);
        // The first round makes what the counts begin with.
        try page.run(source);
        const scope = page.browser.scope;
        const before = scope.slab.stats().total_allocated;
        try page.run(source);
        const asked = scope.slab.stats().total_allocated - before;
        // The newest of the dead wait, and the first ones after a collection come before its dead have ended.
        if (asked > case.objects * round_size * 3 / 10) {
            std.debug.print("{s}: {d} of {d} asked of the heap\n", .{ case.what, asked, case.objects * round_size });
            failed = true;
        }
        try page.run("TestUtils.gc();");
        while (!page.browser.agent_host.deferred_teardown.isEmpty()) _ = try page.browser.runEventLoopBlocking(20);
    }
    try testing.expect(!failed);
}

test "evt657 r37: an element that an event was the last to have, and a click's event, leave their storage to the next" {
    try h.onFreshThread(askedOfTheHeap);
}

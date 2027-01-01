//! What a page has dropped and a collection has found dead waits for the event loop, which frees it between two tasks by the clock
//! (src/browser/event_loop.zig `runDeferredTeardown`). On a host that is slow enough each task makes more than goes in its turn. This is such a
//! host at its worst: the clock gives nothing, and a turn frees what it frees whatever the clock says. What waits has to stand still then, and
//! not to grow with the tasks: past 25,000 nodes a turn frees down to them, however long it takes (`DeferredTeardown.loop_low_water`). A page with tasks of 1 MB
//! each had 3.3 MB waiting so after 200 of them and after 400, and 27 MB where each node is a text of 2 KB (GitHub #2496).
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const give_up = @import("give_up");
const runtime = h.runtime;

const mb = 1024 * 1024;

/// What each of 160 tasks makes and drops, with no pause between two of them: 2,000 nodes and 1,200, where a turn frees 512 at the least.
const Kind = struct { name: []const u8, make: []const u8 };

const kinds = [_]Kind{
    .{ .name = "documents", .make =
    \\const text = '<ul>' + '<li>one <b>and</b> more</li>'.repeat(100) + '</ul>';
    \\globalThis.make = () => { for (let i = 0; i < 4; i++) new DOMParser().parseFromString(text, 'text/html').body.childNodes.length; };
    },
    .{ .name = "documents of long texts", .make =
    \\const text = ('<p>' + 'x'.repeat(2000)).repeat(300);
    \\globalThis.make = () => { for (let i = 0; i < 2; i++) new DOMParser().parseFromString(text, 'text/html').body.childNodes.length; };
    },
};

/// Of the 2,000 or the 1,200 nodes of one 512 go in its turn, so the number down to which a turn frees has been come to after 40 tasks, and the second half of 160 has what the
/// first had; where there is no such number, twice that. Four hundred took a busy host more than the minute that a test has (GitHub #2594).
const tasks = 160;

fn standsStill(kind: Kind) !void {
    const page = try h.Page.open();
    defer page.close();
    const loop = page.browser.event_loop orelse return error.NoLoop;
    loop.teardown_turn_ns = 0;
    const queue = loop.deferred_teardown orelse return error.NoQueue;
    const memory = &page.browser.scope.dom_memory;
    try page.run(kind.make);
    try page.run(
        \\globalThis.done = 0;
        \\const channel = new MessageChannel();
        \\channel.port1.onmessage = () => { make(); if (++done < 160) channel.port2.postMessage(0); };
        \\channel.port2.postMessage(0);
    );
    const start = memory.held();
    // The most of each half: bytes and nodes that were found dead and wait.
    var dead: [2]usize = @splat(0);
    var nodes: [2]usize = @splat(0);
    var held: [2]usize = @splat(0);
    const deadline = give_up.Deadline.default();
    while (true) {
        const context = page.browser.current_context orelse return error.NoPage;
        const text = try context.evaluateScriptToString("done", testing.allocator);
        defer testing.allocator.free(text);
        const done = try std.fmt.parseInt(usize, text, 10);
        if (done >= tasks) break;
        if (!deadline.on("its 160 tasks")) return error.TestConditionNeverCame;
        _ = try page.browser.runEventLoopBlocking(0);
        const half = @intFromBool(done >= tasks / 2);
        dead[half] = @max(dead[half], memory.dying);
        nodes[half] = @max(nodes[half], queue.pendingNodes());
        held[half] = @max(held[half], memory.held() -| start);
    }
    errdefer std.debug.print("{s}: at most {d} KB and {d} nodes dead and waiting in the first {d} tasks, {d} KB and {d} nodes in the second; the page held {d} and {d} KB more than before\n", .{
        kind.name, dead[0] / 1024, nodes[0], tasks / 2, dead[1] / 1024, nodes[1], held[0] / 1024, held[1] / 1024,
    });
    // A turn frees down to this many, whatever waits.
    try testing.expect(nodes[1] <= runtime.gc.DeferredTeardown.loop_low_water + runtime.gc.DeferredTeardown.slice_budget);
    try testing.expect(dead[1] <= dead[0] + mb);
    try testing.expect(held[1] <= held[0] + mb);
}

test "on a host too slow for it, the documents that a page drops in each of its tasks do not pile up" {
    try h.onFreshThread(struct {
        fn run() !void {
            try standsStill(kinds[0]);
        }
    }.run);
}

test "on a host too slow for it, the long texts that a page drops in each of its tasks do not pile up" {
    try h.onFreshThread(struct {
        fn run() !void {
            try standsStill(kinds[1]);
        }
    }.run);
}

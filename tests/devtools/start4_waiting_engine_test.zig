//! A client of the devtools server, and a Browser whose agent waits for the engine's half of it (GitHub #1981).
//!
//! - Guarded: a browser that waits for a client has no agent of the engine's, nor for a page without a script.
//! - Guarded: a client that attaches to a page has one made, once, and finds the page.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const engine = @import("engine");
const give_up = @import("give_up");
const Harness = @import("cdpd1_harness.zig").Harness;

/// How many agents of the engine's own the process has made.
fn made() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, "engine_agents_made")) return c.value;
    return error.CounterMissing;
}

test "a browser that waits for a client has no agent of the engine's, whatever pages without a script it shows, and a client that attaches has one made" {
    const before = try made();
    {
        const host = try browser_mod.BrowserHost.start(testing.allocator, .{});
        defer host.stop();
        const tabs = try host.listTabs(testing.allocator);
        defer browser_mod.Browser.freeTabs(testing.allocator, tabs);
        testing.allocator.free(try host.navigate(testing.allocator, tabs[0].id, "data:text/html,<p>text", .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) }));
        try testing.expectEqual(before, try made());
    }
    // A session of a page is one of the engine's inspector from its first moment: the clients that people use ask it at once (Runtime.enable).
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try h.load("data:text/html,<p>text");
    for (0..2) |_| {
        const said = try h.call("Runtime.evaluate", "{\"expression\":\"document.body.textContent\"}");
        try testing.expectEqualStrings("text", said.object.get("result").?.object.get("value").?.string);
        try testing.expectEqual(before + 1, try made());
    }
}

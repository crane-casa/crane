//! What native code makes for an element script never touched goes with the
//! element (GitHub #785).
//!
//! Selector matching asks a control for its ValidityState, and an XPath
//! attribute step makes Attr nodes, on elements that may have no wrapper. The
//! element keeps such an object by an edge from its own wrapper, and an edge
//! from an owner that has none yet is a strong hold until it gets one or is
//! torn down. So the object must not count the element back: the count would
//! put the teardown off, and the hold the end of the count, until the page
//! ended. Both objects keep their element by an edge of their own instead,
//! which gives the element its wrapper, and the two go together.
//!
//! Each case asks once, of a tree script holds by its root alone, and drops it.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const give_up = @import("give_up");

/// Collections, and turns of the event loop until every tree they let go of is
/// freed.
fn settle(page: h.Page) !void {
    try page.collect();
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (page.browser.agent_host.deferred_teardown.isEmpty()) return;
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
}

const Case = struct { what: []const u8, ask: []const u8 };
const cases = [_]Case{
    .{ .what = "a validity a selector asked for", .ask = "host.matches(':has(input:invalid)')" },
    .{ .what = "a range a selector asked for", .ask = "!host.matches(':has(input:out-of-range)')" },
    .{ .what = "an attribute node XPath made", .ask = "document.evaluate('count(.//@id)', host, null, XPathResult.NUMBER_TYPE, null).numberValue === 2" },
};

fn untouchedOwners() !void {
    const page = try h.Page.open();
    defer page.close();
    var kept: usize = 0;
    inline for (cases) |case| {
        // Once before it is counted: what the page makes once is made.
        for (0..2) |round| {
            try settle(page);
            const before = dom.instance_bridge.entryCount(page.browser.scope);
            try page.run(
                \\{
                \\  const host = document.createElement('div');
                \\  host.innerHTML = '<form id=f><input id=a type=number min=1 max=5 required></form>';
            ++ "\n  if (!(" ++ case.ask ++ ")) throw new Error('the answer');\n}");
            try settle(page);
            const after = dom.instance_bridge.entryCount(page.browser.scope);
            if (round == 1 and after != before) {
                std.debug.print("{s}: {d} nodes before, {d} after its tree was dropped\n", .{ case.what, before, after });
                kept += 1;
            }
        }
    }
    try testing.expectEqual(@as(usize, 0), kept);
}

test "evt657 r7: a tree script dropped goes, whatever a selector or XPath made for its elements" {
    try h.onFreshThread(untouchedOwners);
}

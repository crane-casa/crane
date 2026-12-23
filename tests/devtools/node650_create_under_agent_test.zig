//! GitHub #650: `document.createElement(name)` made as the document's last element of the name was, under a DevTools client
//! (dom.prepared_elements; [ruling ins653-46], [ruling parse2-54]).
//!
//! - With the DOM and CSS domains open, as every client that drives a page has them, it stays so: no agent is told of a node
//!   before it is put into a tree the client has.
//! - With DOM.setNodeStackTracesEnabled each node is made by the steps, and has the script that made it.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const engine = @import("engine");
const Browser = @import("browser").Browser;
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

/// The page's agent's direct member calls so far, read where the page runs: on the Browser's thread, in the page's realm.
fn directCalls(h: *Harness) !i64 {
    const Read = struct {
        value: i64 = -1,

        fn onItsThread(context: ?*anyopaque, browser: *Browser) void {
            engine.runInRealm(browser.getRealm() orelse return, steps, context) catch return;
        }

        fn steps(context: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            var buffer: [32 * 1024]u8 = undefined;
            var fixed = std.heap.FixedBufferAllocator.init(&buffer);
            const counters = engine.diagnosticCounters(fixed.allocator()) catch return;
            for (counters) |c| if (std.mem.eql(u8, c.name, "direct_member_calls")) {
                self.value = c.value;
            };
        }
    };
    var read: Read = .{};
    try h.host.call(&read, Read.onItsThread);
    return if (read.value < 0) error.CounterMissing else read.value;
}

const make_two_hundred = "(function () { for (let i = 0; i < 200; i++) document.createElement('div'); })();";

/// How many of two hundred were made from the call's own words.
fn madeDirectly(h: *Harness) !i64 {
    try h.run(make_two_hundred);
    const before = try directCalls(h);
    try h.run(make_two_hundred);
    return try directCalls(h) - before;
}

test "node650: an open DOM and CSS domain leave createElement as short as it is" {
    // Counted in Debug builds (engine.diagnosticCounters).
    if (builtin.mode != .debug) return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try harness.setUp(&h, harness.page, null);
    _ = try h.call("CSS.enable", "{}");
    try testing.expect(try madeDirectly(&h) >= 190);
}

test "node650: with DOM.setNodeStackTracesEnabled every element made by script has its script, the first of its name and the third" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try harness.setUp(&h, harness.page, null);
    // Prepared before the client asks.
    try h.run(make_two_hundred);
    _ = try h.call("DOM.setNodeStackTracesEnabled", "{\"enable\":true}");
    if (builtin.mode == .debug) try testing.expectEqual(@as(i64, 0), try madeDirectly(&h));
    _ = try h.call("Runtime.evaluate", "{\"expression\":\"function makeThem() { for (const name of ['div', 'i', 'i', 'i']) document.getElementById('b').appendChild(document.createElement(name)).className = 'made'; } makeThem();\"}");
    const root = try h.call("DOM.getDocument", "{\"depth\":-1}");
    const found = try h.call("DOM.querySelectorAll", try std.fmt.allocPrint(h.arena(), "{{\"nodeId\":{d},\"selector\":\".made\"}}", .{root.object.get("root").?.object.get("nodeId").?.integer}));
    const ids = found.object.get("nodeIds").?.array.items;
    try testing.expectEqual(@as(usize, 4), ids.len);
    for (ids) |id| {
        const traces = try h.call("DOM.getNodeStackTraces", try std.fmt.allocPrint(h.arena(), "{{\"nodeId\":{d}}}", .{id.integer}));
        const frames = (traces.object.get("creation") orelse return error.NoStack).object.get("callFrames").?.array.items;
        try testing.expect(frames.len >= 1);
        try testing.expectEqualStrings("makeThem", frames[0].object.get("functionName").?.string);
    }
}

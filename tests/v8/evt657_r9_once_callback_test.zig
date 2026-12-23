//! Lane evt657 round 9: a `once` listener's callback between its list and its
//! call.
//!
//! DOM inner invoke step 2.5 takes a `once` listener out of its target's list
//! before step 2.11 calls it. A list keeps its callbacks by traced holds
//! (engine.TracedHold): the collector finds them through the target, so from
//! that moment nothing names the callback, and an inline function has no
//! other holder. The call reads it last, after everything it needs is made -
//! the event's wrapper, for an event the user agent fires - and each of those
//! allocations can start a full collection. (The call took a hold of its own
//! first until commit 28eeb7dbd.)
//!
//! The collection here runs where such an allocation would start it: as the
//! callback's invocation begins (runtime.gc.TeardownProbe.on_callback).

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const fixture = @import("evt657_page.zig");

const DeferredTeardown = runtime.gc.DeferredTeardown;

/// A full collection as each callback's invocation begins.
const Collector = struct {
    agent: *engine.Agent,
    runs: usize = 0,

    fn collect(context: ?*anyopaque) void {
        const self: *Collector = @ptrCast(@alignCast(context.?));
        self.runs += 1;
        engine.requestGarbageCollection(self.agent);
    }
};

fn expectCalled(page: *fixture.Page, queue: *DeferredTeardown, comptime target: []const u8, comptime callback: []const u8) !void {
    try fixture.ok(page.realm, "globalThis.log = []; globalThis.target = " ++ target ++ ";" ++
        "target.addEventListener('ping', " ++ callback ++ ", { once: true }); globalThis.ev = new Event('ping'); 'ok'");
    // Twice: the second dispatch finds no listener.
    for ([_]usize{ 1, 0 }) |calls| {
        var collector: Collector = .{ .agent = page.agent };
        queue.probe.on_callback = .{ .context = &collector, .call = Collector.collect };
        const result = fixture.fireFromNative(page.realm, "target", "ev");
        queue.probe.on_callback = null;
        try testing.expect(try result);
        try testing.expectEqual(calls, collector.runs);
    }
    try fixture.expect(page.realm, "log.join(' ')", "once ping true");
}

test "evt657 r9: a once listener's callback, out of the list before its call, is there after a collection in between" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try fixture.Page.makeWithQueue(.{}, &queue);
    defer page.end();
    const function = "function (e) { log.push('once ' + e.type + ' ' + (this === target)); }";
    const object = "({ handleEvent(e) { log.push('once ' + e.type + ' ' + (this !== target)); } })";
    try expectCalled(&page, &queue, "document.body.appendChild(document.createElement('div'))", function);
    try expectCalled(&page, &queue, "document.body.appendChild(document.createElement('div'))", object);
    // A target that is no node keeps its list in its own state.
    try expectCalled(&page, &queue, "window", function);
    try expectCalled(&page, &queue, "new EventTarget()", function);
}

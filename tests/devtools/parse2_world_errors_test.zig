//! An error that a callback of an isolated world threw (GitHub #1353): the `error` event is for the listeners of that world, and a DevTools
//! client is told of it in that world's context, whoever called the callback - an observer, an idle period, a canvas. The page's own
//! `window.onerror` hears nothing of what a client's script does beside it. A timer, a listener and a frame's callback were right; what ran by
//! an observer was told to the page as its own. Chrome 159 answered as is expected below.
const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const platform = @import("platform");
const events = @import("page_events.zig");

const page =
    \\<!doctype html><title>worlds</title><p id=p style="width: 50px; height: 50px">p</p><canvas id=c></canvas>
    \\<script>globalThis.heard = []; addEventListener('error', e => heard.push(e.message));</script>
;

/// How each callback comes to run: `fail(name)` throws in it, and ends the wait in a later task.
const ways = [_][2][]const u8{
    .{ "timer", "setTimeout(() => fail('timer'))" },
    .{ "listener", "p.addEventListener('click', () => fail('listener'), { once: true }); p.click()" },
    .{ "microtask", "queueMicrotask(() => fail('microtask'))" },
    .{ "frame", "requestAnimationFrame(() => fail('frame'))" },
    .{ "mutation", "new MutationObserver((_, o) => { o.disconnect(); fail('mutation'); }).observe(p, { attributes: true }); p.title = 'x'" },
    .{ "resize", "new ResizeObserver((_, o) => { o.disconnect(); fail('resize'); }).observe(p)" },
    .{ "intersection", "new IntersectionObserver((_, o) => { o.disconnect(); fail('intersection'); }).observe(p)" },
    .{ "performance", "new PerformanceObserver((_, o) => { o.disconnect(); fail('performance'); }).observe({ entryTypes: ['mark'] }); performance.mark('m')" },
    .{ "idle", "requestIdleCallback(() => fail('idle'))" },
    .{ "canvas", "c.toBlob(() => fail('canvas'))" },
};

test "an error of an isolated world's callback is told to that world, whoever called it" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var f: events.Fixture = .{};
    try f.start(.{}, &.{.{ "/", page, "" }});
    defer f.stop();
    try f.enable();
    try f.navigate("/");
    const arena = f.arena_state.allocator();
    const tree = try f.call("Page.getFrameTree", "{}");
    const made = try f.call("Page.createIsolatedWorld", try std.fmt.allocPrint(arena, "{{\"frameId\":\"{s}\",\"worldName\":\"beside\"}}", .{cdp.stringAt(tree, "frameTree.frame.id").?}));
    const world = made.object.get("executionContextId").?.integer;
    _ = try inWorld(&f, world, "globalThis.heard = [], addEventListener('error', e => heard.push(e.message)), ''");
    for (ways) |way| {
        errdefer std.debug.print("{s}\n", .{way[0]});
        const start = f.rec.log.items.len;
        const heard = try inWorld(&f, world, try std.fmt.allocPrint(arena, "new Promise(done => {{ const fail = name => {{ setTimeout(() => done(heard.splice(0).join())); throw new Error(name); }}; {s}; }})", .{way[1]}));
        try testing.expectEqualStrings("", try f.evaluate("heard.splice(0).join()"));
        try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "Error: {s}", .{way[0]}), heard);
        const told = f.rec.at(f.rec.eventIndex("Runtime.exceptionThrown", f.session, start, &.{}) orelse return error.NotTold);
        try testing.expectEqual(world, (cdp.at(told, "params.exceptionDetails.executionContextId") orelse return error.NoContext).integer);
    }
}

fn inWorld(f: *events.Fixture, world: i64, expression: []const u8) ![]const u8 {
    const answer = try f.call("Runtime.evaluate", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"expression\":{f},\"contextId\":{d},\"returnByValue\":true,\"awaitPromise\":true}}", .{ std.json.fmt(expression, .{}), world }));
    if (cdp.at(answer, "exceptionDetails")) |details| {
        std.debug.print("{f}\n", .{std.json.fmt(details, .{})});
        return error.ScriptThrew;
    }
    return cdp.stringAt(answer, "result.value") orelse error.NoAnswer;
}

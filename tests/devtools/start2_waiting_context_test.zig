//! A client of the devtools server, and a tab's first document whose realm waits for the engine (GitHub #1977): Chrome makes a page's context where a script,
//! an extension or DevTools first asks for it (WindowProxy::InitializeIfNeeded), and tells its inspector then.
//!
//! - Guarded: a tab that a client has opened and attached to has no context until a command of the client's needs one.
//! - Guarded: each of the ways to it finds the tab's page: an evaluation that names no context, Runtime.enable, an isolated world, a script for new documents.
//! - Guarded: with Runtime enabled the client hears of the context once, and of the next page's as ever.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const engine = @import("engine");
const Harness = @import("cdpd1_harness.zig").Harness;

/// How many contexts the Browser's windows have got, counted on its thread.
fn contexts(h: *Harness) !i64 {
    const Count = struct {
        n: ?i64 = null,
        fn run(ctx: ?*anyopaque, _: *browser_mod.Browser) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            const counters = engine.diagnosticCounters(std.heap.c_allocator) catch return;
            defer std.heap.c_allocator.free(counters);
            for (counters) |c| if (std.mem.eql(u8, c.name, "window_contexts_made")) {
                self.n = c.value;
            };
        }
    };
    var count: Count = .{};
    try h.host.call(&count, Count.run);
    return count.n orelse error.CounterMissing;
}

fn textOf(answer: std.json.Value) []const u8 {
    return answer.object.get("result").?.object.get("value").?.string;
}

/// The contexts that the client has been told of since `from`: how many, and the name of the last.
fn told(h: *Harness, from: usize) !struct { n: usize, id: i64 } {
    h.drain();
    var n: usize = 0;
    var id: i64 = 0;
    for (h.seen.items[from..]) |message| {
        const method = message.value.object.get("method") orelse continue;
        if (!std.mem.eql(u8, method.string, "Runtime.executionContextCreated")) continue;
        n += 1;
        id = message.value.object.get("params").?.object.get("context").?.object.get("id").?.integer;
    }
    return .{ .n = n, .id = id };
}

test "a tab that a client watches has no context until a command needs one" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    for ([_][]const u8{ "Page.enable", "DOM.enable", "Network.enable", "Page.getFrameTree" }) |method| _ = try h.call(method, "{}");
    try testing.expectEqual(0, try contexts(&h));
    // V8 takes the page's own context where the command names none.
    try testing.expectEqualStrings("about:blank", textOf(try h.call("Runtime.evaluate", "{\"expression\":\"document.URL\"}")));
    try testing.expectEqual(1, try contexts(&h));
    try testing.expectEqualStrings("true", textOf(try h.call("Runtime.evaluate", "{\"expression\":\"String(window === globalThis)\"}")));
    try testing.expectEqual(1, try contexts(&h));
}

test "a client that enables Runtime hears of the first document's context once, and of the next page's" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Page.enable", "{}");
    try testing.expectEqual(0, try contexts(&h));
    _ = try h.call("Runtime.enable", "{}");
    const first = try told(&h, 0);
    try testing.expectEqual(1, first.n);
    const from = h.seen.items.len;
    try h.load("data:text/html,<p>text");
    const next = try told(&h, from);
    try testing.expectEqual(1, next.n);
    try testing.expect(next.id != first.id);
    // The first one was told and never made (GitHub #2181), and so is that of a page
    // without a script (GitHub #1981).
    try testing.expectEqual(0, try contexts(&h));
    try testing.expectEqualStrings("text", textOf(try h.call("Runtime.evaluate", "{\"expression\":\"document.body.textContent\"}")));
    try testing.expectEqual(1, try contexts(&h));
}

test "an isolated world of a first document that waits is one beside the page's own" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const tree = try h.call("Page.getFrameTree", "{}");
    const frame = tree.object.get("frameTree").?.object.get("frame").?.object.get("id").?.string;
    const world = try h.call("Page.createIsolatedWorld", try std.fmt.allocPrint(h.arena(), "{{\"frameId\":\"{s}\",\"worldName\":\"mine\"}}", .{frame}));
    const id = world.object.get("executionContextId").?.integer;
    try testing.expectEqualStrings("about:blank", textOf(try h.call("Runtime.evaluate", try std.fmt.allocPrint(h.arena(), "{{\"contextId\":{d},\"expression\":\"globalThis.mine = 1; document.URL\"}}", .{id}))));
    try testing.expectEqualStrings("undefined", textOf(try h.call("Runtime.evaluate", "{\"expression\":\"typeof mine\"}")));
}

test "a script for new documents that a client brings to a tab whose first document waits runs in the next one" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Page.enable", "{}");
    _ = try h.call("Page.addScriptToEvaluateOnNewDocument", "{\"source\":\"globalThis.early = document.URL\"}");
    try testing.expectEqual(0, try contexts(&h));
    try h.load("data:text/html,<p>text");
    try testing.expectEqualStrings("data:text/html,<p>text", textOf(try h.call("Runtime.evaluate", "{\"expression\":\"early\"}")));
    try testing.expectEqual(1, try contexts(&h));
}

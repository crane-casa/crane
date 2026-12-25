//! The Runtime domain on the session of each kind of worker (GitHub #1258).
//! `worker.evaluate()` of Playwright and Puppeteer waits for
//! Runtime.executionContextCreated before it sends anything: Crane answered
//! Runtime.enable and told of no context, so it waited for good, and
//! Runtime.evaluate "wasn't found". Chrome 160.0.8195.19
//! (wpt-results/lanes/evt657/clients/worker-runtime-chrome.txt): one context,
//! id 1, `origin` the URL of the worker's script, `name` the worker's; what the
//! worker logs and throws is told on its own session.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

const Kind = struct {
    type: []const u8,
    /// Starts one on the page.
    source: []const u8,
    script: []const u8,
    name: []const u8 = "",
    global: []const u8,
    /// Its session attaches on the page's, else on the browser's.
    of_page: bool = false,
    /// A page's session has the service workers of its origin too, and holds
    /// them as well (Chrome's FrameAutoAttacher).
    held_by_page_too: bool = false,
};

const kinds = [_]Kind{
    .{ .type = "worker", .source = "window.log = []; window.w = new Worker('/dw.js', { name: 'named' }); 0", .script = "/dw.js", .name = "named", .global = "DedicatedWorkerGlobalScope", .of_page = true },
    .{ .type = "shared_worker", .source = "window.sh = new SharedWorker('/shared.js', 'both'); sh.port.start(); 0", .script = "/shared.js", .name = "both", .global = "SharedWorkerGlobalScope" },
    .{ .type = "service_worker", .source = "window.registered = navigator.serviceWorker.register('/sw.js'); 0", .script = "/sw.js", .global = "ServiceWorkerGlobalScope", .held_by_page_too = true },
};

/// The session of the next worker of `kind`, copied into `buffer`: attached and
/// waiting for the debugger.
fn attached(fx: *Fixture, kind: Kind, buffer: []u8) ![]const u8 {
    fx.allocator.free(try fx.evaluate(kind.source));
    const event = try fx.awaitEvent("Target.attachedToTarget", if (kind.of_page) fx.page_session else "", kind.type);
    defer event.deinit();
    return fixture.sessionOf(event.value, buffer);
}

/// `method`'s answer on `session` at `path`, printed as JSON and compared.
fn expectAnswer(fx: *Fixture, session: []const u8, method: []const u8, params: []const u8, path: []const u8, expected: []const u8) !void {
    const answer = try fx.call(method, params, session);
    defer answer.deinit();
    errdefer std.debug.print("{s} {s}: {s}\n", .{ method, params, cdp.stringAt(answer.value, "error.message") orelse "no error" });
    const value = cdp.at(answer.value, path) orelse return error.NoAnswer;
    const text = try std.fmt.allocPrint(fx.allocator, "{f}", .{std.json.fmt(value, .{})});
    defer fx.allocator.free(text);
    try testing.expectEqualStrings(expected, text);
}

test "each kind of worker tells its session of its one context and runs what the session asks, while it waits for the debugger and once it runs" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = true, .browser_auto_attach = true });
    defer fx.close();

    for (kinds) |kind| {
        errdefer std.debug.print("a {s}\n", .{kind.type});
        var buffer: [64]u8 = undefined;
        const session = try attached(&fx, kind, &buffer);
        try fx.ok("Runtime.enable", "{}", session);
        // Told behind the answer or before it: it is there by now.
        const created = for (fx.client.?.queued.items) |text| {
            if (std.mem.indexOf(u8, text, "Runtime.executionContextCreated") != null and std.mem.indexOf(u8, text, session) != null) break text;
        } else return error.NoContext;
        const context = try std.json.parseFromSlice(std.json.Value, fx.allocator, created, .{});
        defer context.deinit();
        try testing.expectEqual(@as(i64, 1), cdp.at(context.value, "params.context.id").?.integer);
        try testing.expectEqualStrings(kind.name, cdp.stringAt(context.value, "params.context.name").?);
        try testing.expect(std.mem.endsWith(u8, cdp.stringAt(context.value, "params.context.origin").?, kind.script));

        try expectAnswer(&fx, session, "Runtime.evaluate", "{\"expression\":\"self.before = self.constructor.name\"}", "result.result.value", try std.fmt.bufPrint(buffer[session.len..], "\"{s}\"", .{kind.global}));
        try fx.ok("Runtime.runIfWaitingForDebugger", "{}", session);
        if (kind.held_by_page_too) {
            const event = try fx.awaitEvent("Target.attachedToTarget", fx.page_session, kind.type);
            defer event.deinit();
            var of_page: [64]u8 = undefined;
            try fx.ok("Runtime.runIfWaitingForDebugger", "{}", try fixture.sessionOf(event.value, &of_page));
        }
        const ran = try fx.awaitEvent("Inspector.workerScriptLoaded", session, null);
        ran.deinit();
        // What the session set before the script ran is there, and a promise
        // that a timer settles is awaited.
        try expectAnswer(&fx, session, "Runtime.evaluate", "{\"expression\":\"new Promise((r) => setTimeout(() => r(before.length > 0), 1))\",\"awaitPromise\":true}", "result.result.value", "true");
        try expectAnswer(&fx, session, "Runtime.callFunctionOn", "{\"functionDeclaration\":\"function (a) { return [this === self, a + 1]; }\",\"arguments\":[{\"value\":3}],\"executionContextId\":1,\"returnByValue\":true}", "result.result.value", "[true,4]");
        try expectAnswer(&fx, session, "Runtime.evaluate", "{\"expression\":\"nobody.there\"}", "result.exceptionDetails.exception.className", "\"ReferenceError\"");
    }
}

test "a worker's log and what it throws are told on its own session, and an object keeps its id until it is released" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = true });
    defer fx.close();
    try fx.ok("Runtime.enable", "{}", fx.page_session);
    var buffer: [64]u8 = undefined;
    const session = try attached(&fx, kinds[0], &buffer);
    try fx.ok("Runtime.enable", "{}", session);
    try fx.ok("Runtime.runIfWaitingForDebugger", "{}", session);

    try fx.ok("Runtime.evaluate", "{\"expression\":\"console.warn('told', 7); setTimeout(() => { throw new TypeError('late'); }, 0); 0\"}", session);
    const logged = try fx.awaitEvent("Runtime.consoleAPICalled", session, null);
    defer logged.deinit();
    try testing.expectEqualStrings("warning", cdp.stringAt(logged.value, "params.type").?);
    try testing.expectEqualStrings("told", cdp.stringAt(cdp.at(logged.value, "params.args").?.array.items[0], "value").?);
    const thrown = try fx.awaitEvent("Runtime.exceptionThrown", session, null);
    defer thrown.deinit();
    try testing.expectEqualStrings("TypeError", cdp.stringAt(thrown.value, "params.exceptionDetails.exception.className").?);
    for (fx.client.?.queued.items) |text| {
        if (std.mem.indexOf(u8, text, fx.page_session) != null) try testing.expect(std.mem.indexOf(u8, text, "Runtime.consoleAPICalled") == null);
    }

    const made = try fx.call("Runtime.evaluate", "{\"expression\":\"({ a: 1, b: { c: 2 } })\"}", session);
    defer made.deinit();
    const id = cdp.stringAt(made.value, "result.result.objectId") orelse return error.NoObject;
    var params_buffer: [256]u8 = undefined;
    const by_id = try std.fmt.bufPrint(&params_buffer, "{{\"objectId\":\"{s}\",\"ownProperties\":true}}", .{id});
    const properties = try fx.call("Runtime.getProperties", by_id, session);
    defer properties.deinit();
    try testing.expectEqual(@as(usize, 2), (cdp.at(properties.value, "result.result") orelse return error.NoProperties).array.items.len);
    try fx.ok("Runtime.releaseObject", by_id, session);
    const gone = try fx.call("Runtime.getProperties", by_id, session);
    defer gone.deinit();
    try testing.expect(cdp.at(gone.value, "error") != null);
}

test "two sessions on one worker have each their own view of it, and one that comes late hears what the worker logged; a worker that ends with commands waiting leaks nothing" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = true, .browser_auto_attach = true });
    defer fx.close();
    var buffer: [64]u8 = undefined;
    const first = try attached(&fx, kinds[1], &buffer);
    try fx.ok("Runtime.enable", "{}", first);
    try fx.ok("Runtime.runIfWaitingForDebugger", "{}", first);
    try fx.ok("Runtime.evaluate", "{\"expression\":\"console.log('kept'); self.seen = 1\"}", first);

    // The worker's target, from the list.
    const listed = try fx.call("Target.getTargets", "{\"filter\":[{\"type\":\"shared_worker\"}]}", "");
    defer listed.deinit();
    const target = cdp.stringAt(cdp.at(listed.value, "result.targetInfos").?.array.items[0], "targetId").?;
    var params_buffer: [128]u8 = undefined;
    const attached_again = try fx.call("Target.attachToTarget", try std.fmt.bufPrint(&params_buffer, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{target}), "");
    defer attached_again.deinit();
    const second = cdp.stringAt(attached_again.value, "result.sessionId") orelse return error.NoSession;
    try fx.ok("Runtime.enable", "{}", second);
    const kept = try fx.awaitEvent("Runtime.consoleAPICalled", second, null);
    kept.deinit();
    try fx.ok("Target.detachFromTarget", try std.fmt.bufPrint(&params_buffer, "{{\"sessionId\":\"{s}\"}}", .{first}), "");
    try expectAnswer(&fx, second, "Runtime.evaluate", "{\"expression\":\"self.seen\"}", "result.result.value", "1");

    // A worker whose script never comes: a session can attach, and its
    // commands wait for a realm that is never made.
    fx.allocator.free(try fx.evaluate("window.hung = new Worker('/hang?worker'); 0"));
    const created = try fx.awaitEvent("Target.targetCreated", "", "worker");
    defer created.deinit();
    const early = try fx.call("Target.attachToTarget", try std.fmt.bufPrint(&params_buffer, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{cdp.stringAt(created.value, "params.targetInfo.targetId").?}), "");
    defer early.deinit();
    _ = try fx.sendOnly("Runtime.enable", "{}", cdp.stringAt(early.value, "result.sessionId") orelse return error.NoSession);
    fx.allocator.free(try fx.evaluate("hung.terminate(); 0"));
    const destroyed = try fx.awaitEvent("Target.targetDestroyed", "", null);
    destroyed.deinit();
}

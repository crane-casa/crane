//! A function queueMicrotask() queued while the debugger has the page paused
//! waits (lane evt657 round 5, GitHub #665): the pause is inside the script
//! that queued it, so no checkpoint runs before the script goes on - and it
//! runs once the script has ended. So does what is queued in a pause inside
//! a microtask (round 6, GitHub #658), after the ones that waited already.

const std = @import("std");
const give_up = @import("give_up");
const testing = std.testing;
const browser_mod = @import("browser");
const devtools = @import("devtools");
const cdp = @import("cdp_client.zig");

const BrowserHost = browser_mod.BrowserHost;
const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true });

/// A page session on `host`'s one tab, on a connection of its own.
fn attachPage(allocator: std.mem.Allocator, server: *devtools.Server) !struct { client: *cdp.Client, session: []u8 } {
    var path_buffer: [96]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "/devtools/browser/{s}", .{server.browser_id.slice()});
    const client = try cdp.Client.openWebSocket(allocator, server.port, path, null);
    errdefer client.close();
    const targets = try client.call("Target.getTargets", "{}", "");
    defer targets.deinit();
    const infos = cdp.at(targets.value, "result.targetInfos").?.array.items;
    if (infos.len == 0) return error.NoTarget;
    var params_buffer: [128]u8 = undefined;
    const attached = try client.call("Target.attachToTarget", try std.fmt.bufPrint(&params_buffer, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{cdp.stringAt(infos[infos.len - 1], "targetId").?}), "");
    defer attached.deinit();
    return .{ .client = client, .session = try allocator.dupe(u8, cdp.stringAt(attached.value, "result.sessionId").?) };
}

test "evt657 r5: a function queued before a debugger pause runs after the script the pause is in, not during it" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const host = try BrowserHost.start(allocator, .{});
    defer host.stop();
    const tab = try host.createTab(.{});
    const loaded = try host.navigate(allocator, tab, "data:text/html,<script>window.log=[]</script>", .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) });
    allocator.free(loaded);
    const server = try devtools.Server.start(allocator, .{ .port = 0, .default_host = host });
    defer server.stop();
    const page = try attachPage(allocator, server);
    defer allocator.free(page.session);
    defer page.client.close();
    const enabled = try page.client.call("Debugger.enable", "{}", page.session);
    enabled.deinit();
    const queued = try page.client.call("Runtime.evaluate", "{\"expression\":\"setTimeout(() => { queueMicrotask(() => log.push('microtask')); debugger; log.push('script'); }, 10); 0\"}", page.session);
    queued.deinit();
    const paused = try page.client.waitEvent("Debugger.paused");
    defer paused.deinit();
    // Script the debugger runs in the pause queues one too.
    const frame = cdp.at(paused.value, "params.callFrames").?.array.items[0];
    var params_buffer: [320]u8 = undefined;
    const evaluated = try page.client.call("Debugger.evaluateOnCallFrame", try std.fmt.bufPrint(&params_buffer, "{{\"callFrameId\":\"{s}\",\"expression\":\"queueMicrotask(() => log.push('queued in the pause')); log.join('; ')\",\"returnByValue\":true}}", .{cdp.stringAt(frame, "callFrameId").?}), page.session);
    defer evaluated.deinit();
    try testing.expectEqualStrings("", cdp.stringAt(evaluated.value, "result.result.value").?);
    const resumed = try page.client.call("Debugger.resume", "{}", page.session);
    resumed.deinit();
    const after = try host.evaluate(allocator, tab, "log.join('; ')", .{}, give_up.hostCall(give_up.default_ms));
    defer after.deinit(allocator);
    try testing.expectEqualStrings("{\"type\":\"string\",\"value\":\"script; microtask; queued in the pause\"}", after.json);
}

test "evt657 r6: what a debugger's pause inside a microtask queues runs after the microtasks that waited, in the order queued" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const host = try BrowserHost.start(allocator, .{});
    defer host.stop();
    const tab = try host.createTab(.{});
    const loaded = try host.navigate(allocator, tab, "data:text/html,<script>window.log=[]</script>", .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) });
    allocator.free(loaded);
    const server = try devtools.Server.start(allocator, .{ .port = 0, .default_host = host });
    defer server.stop();
    const page = try attachPage(allocator, server);
    defer allocator.free(page.session);
    defer page.client.close();
    const enabled = try page.client.call("Debugger.enable", "{}", page.session);
    enabled.deinit();
    const queued = try page.client.call("Runtime.evaluate", "{\"expression\":\"setTimeout(() => { queueMicrotask(() => log.push('1')); queueMicrotask(() => { debugger; log.push('2'); }); queueMicrotask(() => log.push('3')); }, 10); 0\"}", page.session);
    queued.deinit();
    const paused = try page.client.waitEvent("Debugger.paused");
    defer paused.deinit();
    const frame = cdp.at(paused.value, "params.callFrames").?.array.items[0];
    var params_buffer: [400]u8 = undefined;
    const evaluated = try page.client.call("Debugger.evaluateOnCallFrame", try std.fmt.bufPrint(&params_buffer, "{{\"callFrameId\":\"{s}\",\"expression\":\"queueMicrotask(() => log.push('4')); Promise.resolve().then(() => log.push('5')); queueMicrotask(() => log.push('6')); log.join('; ')\",\"returnByValue\":true}}", .{cdp.stringAt(frame, "callFrameId").?}), page.session);
    defer evaluated.deinit();
    try testing.expectEqualStrings("1", cdp.stringAt(evaluated.value, "result.result.value").?);
    const resumed = try page.client.call("Debugger.resume", "{}", page.session);
    resumed.deinit();
    const after = try host.evaluate(allocator, tab, "log.join('; ')", .{}, give_up.hostCall(give_up.default_ms));
    defer after.deinit(allocator);
    try testing.expectEqualStrings("{\"type\":\"string\",\"value\":\"1; 2; 3; 4; 5; 6\"}", after.json);
}

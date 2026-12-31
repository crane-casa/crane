//! GitHub #803: the microtasks of the script a Runtime command runs are part
//! of the command. Against Chrome for Testing 160.0.8195.19 (headless, macOS,
//! raw CDP), which prints for each case what the test here asks for:
//!
//! - they run before the command's answer, which sees what they did, and what
//!   they send - a console message - comes before it;
//! - they run while the command's `timeout` holds, so a loop they come to is
//!   stopped and the page answers the next command; the microtasks queued
//!   behind the loop are gone, and an awaited promise is never answered;
//! - a command handled while the debugger is paused in a script leaves its
//!   microtasks behind that script's.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");
const Fixture = fixture.Fixture;

/// The page's session has told its console messages.
fn open(allocator: std.mem.Allocator) !Fixture {
    var fx = try Fixture.open(allocator, .{});
    errdefer fx.close();
    try fx.ok("Runtime.enable", "{}", fx.page_session);
    return fx;
}

/// `method` on the page's session: the messages its console had sent when the
/// answer came, and the answer's result by value.
fn expectAnswer(fx: *Fixture, method: []const u8, params: []const u8, logged: usize, json: []const u8) !void {
    _ = fx.client.?.dropQueued("Runtime.consoleAPICalled");
    const r = try fx.call(method, params, fx.page_session);
    defer r.deinit();
    errdefer std.debug.print("{s} {s} answered {f}\n", .{ method, params, std.json.fmt(r.value, .{}) });
    try testing.expectEqual(logged, fx.client.?.dropQueued("Runtime.consoleAPICalled"));
    var buffer: [256]u8 = undefined;
    try testing.expectEqualStrings(json, try std.fmt.bufPrint(&buffer, "{f}", .{std.json.fmt(cdp.at(r.value, "result.result.value") orelse return error.NoValue, .{})}));
}

fn expectEvaluation(fx: *Fixture, params: []const u8, logged: usize, json: []const u8) !void {
    return expectAnswer(fx, "Runtime.evaluate", params, logged, json);
}

/// The start of a script whose command has a `timeout`, a time by the clock: the first time that is over while the script itself runs, and it never comes to
/// its microtasks. On a busy machine that happens now and then (GitHub #2444), and here for sure. `name`: the page's note that it has been so.
fn heldBackOnce(comptime name: []const u8) []const u8 {
    return "if (!window." ++ name ++ ") { window." ++ name ++ " = true; for (;;); } ";
}

test "#803: the microtasks of a command's script run before its answer, which sees what they did" {
    var gpa = fixture.LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator());
    defer fx.close();
    try expectEvaluation(&fx, "{\"expression\":\"Promise.resolve().then(() => console.log('micro')); 'x'\"}", 1, "\"x\"");
    try expectEvaluation(&fx, "{\"expression\":\"var o = { a: 1 }; Promise.resolve().then(() => { o.a = 2; }); o\",\"returnByValue\":true}", 0, "{\"a\":2}");
    try expectEvaluation(&fx, "{\"expression\":\"new MutationObserver(() => console.log('observer')).observe(document, { childList: true, subtree: true }); document.body.append('x'); 'y'\"}", 1, "\"y\"");
    // A promise a microtask settles, awaited: the answer comes with it, behind what ran before.
    try expectEvaluation(&fx, "{\"expression\":\"(async () => { await 0; console.log('m'); return 6; })()\",\"awaitPromise\":true}", 1, "6");

    const object = try fx.call("Runtime.evaluate", "{\"expression\":\"({})\"}", fx.page_session);
    defer object.deinit();
    var buffer: [256]u8 = undefined;
    const params = try std.fmt.bufPrint(&buffer, "{{\"functionDeclaration\":\"function () {{ Promise.resolve().then(() => console.log('micro')); return 'z'; }}\",\"objectId\":\"{s}\"}}", .{cdp.stringAt(object.value, "result.result.objectId").?});
    try expectAnswer(&fx, "Runtime.callFunctionOn", params, 1, "\"z\"");
}

test "#803: a command's timeout ends a loop its microtasks come to, and the page answers the next command" {
    var gpa = fixture.LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator());
    defer fx.close();
    // Awaited: its promise never settles, so it has no answer.
    const stopped = try fx.sendOnly("Runtime.evaluate", "{\"expression\":\"" ++ comptime heldBackOnce("one") ++ "(async () => { await 0; window.ran = 9; for (;;); })()\",\"timeout\":40,\"awaitPromise\":true}", fx.page_session);
    try expectEvaluation(&fx, "{\"expression\":\"ran\"}", 0, "9");
    try testing.expect(!try fx.answered(stopped));
    // Not awaited: its value is the answer. What was queued before the loop
    // ran, and what was queued behind it never does.
    try expectEvaluation(&fx, "{\"expression\":\"" ++ comptime heldBackOnce("two") ++ "Promise.resolve().then(() => console.log('before')); Promise.resolve().then(() => { for (;;); }); Promise.resolve().then(() => console.log('behind')); 'x'\",\"timeout\":40}", 1, "\"x\"");
    try expectEvaluation(&fx, "{\"expression\":\"'y'\"}", 0, "\"y\"");
}

test "#803: a mutation observer whose notification was queued behind a loop that a timeout ended is told" {
    var gpa = fixture.LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator());
    defer fx.close();
    // The browser's own bookkeeping outlives the script that was stopped, as
    // when Runtime.terminateExecution stops it: Chrome tells both changes too.
    try expectEvaluation(&fx, "{\"expression\":\"" ++ comptime heldBackOnce("three") ++ "window.seen = 0; new MutationObserver((r) => { seen += r.length; }).observe(document, { childList: true, subtree: true }); Promise.resolve().then(() => { document.body.append('x'); for (;;); }); 'x'\",\"timeout\":40}", 0, "\"x\"");
    try expectEvaluation(&fx, "{\"expression\":\"document.body.append('y'); 'y'\"}", 0, "\"y\"");
    try expectEvaluation(&fx, "{\"expression\":\"seen\"}", 0, "2");
}

test "#803: a command handled while the debugger is paused in a script leaves its microtasks behind that script's" {
    var gpa = fixture.LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try open(gpa.allocator());
    defer fx.close();
    try fx.ok("Debugger.enable", "{}", fx.page_session);
    _ = fx.client.?.dropQueued("Runtime.consoleAPICalled");
    const paused_in = try fx.sendOnly("Runtime.evaluate", "{\"expression\":\"window.order = []; Promise.resolve().then(() => order.push('own')); debugger; 'after'\"}", fx.page_session);
    (try fx.client.?.waitEventOn("Debugger.paused", fx.page_session)).deinit();
    try expectEvaluation(&fx, "{\"expression\":\"Promise.resolve().then(() => order.push('in the pause')); order.length\"}", 0, "0");
    try expectEvaluation(&fx, "{\"expression\":\"order.length\"}", 0, "0");
    try fx.ok("Debugger.resume", "{}", fx.page_session);
    try expectEvaluation(&fx, "{\"expression\":\"order.join()\"}", 0, "\"own,in the pause\"");
    try testing.expect(try fx.answered(paused_in));
}

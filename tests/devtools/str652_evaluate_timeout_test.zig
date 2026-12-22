//! GitHub #708: how long an evaluation may take.
//!
//! - The MCP's evaluate_script takes a `timeout` in milliseconds for the
//!   whole evaluation, the wait for a promise it returns included. Past it
//!   the tool fails and names the limit; a script that still runs then is
//!   stopped, so the page answers the next call. 0, a negative number or none
//!   means the default. (chrome-devtools-mcp v1.13.0 has no such parameter:
//!   this one is Crane's, in the words of its other tools' `timeout`.)
//! - CDP Runtime.evaluate's `timeout`, against Chrome for Testing
//!   160.0.8195.19 (headless, macOS, raw CDP): it ends the script, and what
//!   of an async function runs in the evaluation's own microtasks; it is no
//!   limit on the wait `awaitPromise` asks for. The errors are V8's
//!   inspector's.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const Harness = @import("mcp1_harness.zig").Harness;
const fixture = @import("f3_worker_fixture.zig");
const Fixture = fixture.Fixture;

/// evaluate_script's arguments: the first page, and `rest` after its pageId.
fn onPage(buffer: []u8, rest: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "{{\"pageId\":1,\"waitForStableDom\":false,{s}}}", .{rest});
}

fn expectGives(h: *Harness, rest: []const u8, json: []const u8) !void {
    var arguments: [512]u8 = undefined;
    const r = try h.tool("evaluate_script", try onPage(&arguments, rest));
    var buffer: [256]u8 = undefined;
    testing.expectEqualStrings(try std.fmt.bufPrint(&buffer, "Script ran on page and returned:\n```json\n{s}\n```", .{json}), r.text) catch |err| {
        std.debug.print("for {s}\n", .{rest});
        return err;
    };
    try testing.expect(!r.is_error);
}

fn expectFails(h: *Harness, rest: []const u8, message: []const u8) !void {
    var arguments: [512]u8 = undefined;
    const r = try h.tool("evaluate_script", try onPage(&arguments, rest));
    testing.expectEqualStrings(message, r.text) catch |err| {
        std.debug.print("for {s}\n", .{rest});
        return err;
    };
    try testing.expect(r.is_error);
}

test "#708: evaluate_script lists a timeout, a whole number of milliseconds nobody has to give" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const definition = (try h.definition("evaluate_script")).?;
    const schema = definition.object.get("inputSchema").?.object;
    const timeout = schema.get("properties").?.object.get("timeout") orelse return error.NoTimeout;
    try testing.expectEqualStrings("integer", timeout.object.get("type").?.string);
    try testing.expect(std.mem.indexOf(u8, timeout.object.get("description").?.string, "milliseconds") != null);
    for (schema.get("required").?.array.items) |name| try testing.expect(!std.mem.eql(u8, name.string, "timeout"));
}

test "#708: evaluate_script gives up on a promise that does not settle within its timeout, and says so" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try expectFails(&h, "\"function\":\"() => new Promise(() => {})\",\"timeout\":40", "Error: Evaluation timed out: the promise the script returned did not settle within 40 ms.");
    try expectFails(&h, "\"function\":\"new Promise(() => {})\",\"format\":\"script\",\"timeout\":40", "Error: Evaluation timed out: the promise the script returned did not settle within 40 ms.");
    // The page was not touched: what it ran goes on, and it answers.
    try expectGives(&h, "\"function\":\"() => { window.turns = 0; setInterval(() => turns++, 1); return new Promise((r) => setTimeout(() => r(turns > 0), 20)); }\"", "true");
    try expectFails(&h, "\"function\":\"() => new Promise(() => {})\",\"timeout\":40", "Error: Evaluation timed out: the promise the script returned did not settle within 40 ms.");
    try expectGives(&h, "\"function\":\"() => { const before = turns; return new Promise((r) => setTimeout(() => r(turns > before), 20)); }\",\"timeout\":20000", "true");
}

test "#708: evaluate_script stops a script that still runs at its timeout, and the page answers the next call" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const message = "Error: Evaluation timed out: the script was still running after 40 ms and was stopped.";
    try expectFails(&h, "\"function\":\"() => { window.ran = 1; for (;;); }\",\"timeout\":40", message);
    try expectGives(&h, "\"function\":\"() => ran\"", "1");
    try expectFails(&h, "\"function\":\"window.ran = 2; for (;;);\",\"format\":\"script\",\"timeout\":40", message);
    try expectGives(&h, "\"function\":\"() => ran\"", "2");
    // A loop the function comes to after an await runs in the same call.
    try expectFails(&h, "\"function\":\"async () => { await 0; window.ran = 3; for (;;); }\",\"timeout\":40", message);
    try expectGives(&h, "\"function\":\"() => ran\"", "3");
}

test "#708: evaluate_script within its timeout gives what it gives without one" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    // 0 and less stand for the default, as for the other tools.
    for ([_][]const u8{ "", ",\"timeout\":20000", ",\"timeout\":0", ",\"timeout\":-1" }) |timeout| {
        var buffer: [256]u8 = undefined;
        const say = struct {
            fn say(out: []u8, given: []const u8, more: []const u8) ![]const u8 {
                return std.fmt.bufPrint(out, "\"function\":\"{s}\"{s}", .{ given, more });
            }
        }.say;
        try expectGives(&h, try say(&buffer, "() => ({a: [1, null]})", timeout), "{\"a\":[1,null]}");
        try expectGives(&h, try say(&buffer, "async () => ({a: 2})", timeout), "{\"a\":2}");
        try expectGives(&h, try say(&buffer, "() => new Promise((r) => setTimeout(() => r('late'), 5))", timeout), "\"late\"");
        try expectGives(&h, try say(&buffer, "() => undefined", timeout), "undefined");
        try expectFails(&h, try say(&buffer, "() => { throw new TypeError('at once'); }", timeout), "Error: at once");
        try expectFails(&h, try say(&buffer, "async () => { await 0; throw new TypeError('later'); }", timeout), "Error: later");
        try expectFails(&h, try say(&buffer, "() => Promise.reject({code: 7})", timeout), "Error: {\"code\":7}");
        var script: [288]u8 = undefined;
        try expectGives(&h, try say(&script, "1 + 2\",\"format\":\"script", timeout), "3");
        try expectGives(&h, try say(&script, "({b: 1})\",\"format\":\"script", timeout), "{\"b\":1}");
        try expectGives(&h, try say(&script, "Promise.resolve({b: 2})\",\"format\":\"script", timeout), "{\"b\":2}");
        try expectFails(&h, try say(&script, "Promise.reject(new Error('no'))\",\"format\":\"script", timeout), "Error: no");
    }
}

/// Runtime.evaluate on the page's session, its answer.
fn evaluateOverCdp(fx: *Fixture, params: []const u8) !std.json.Parsed(std.json.Value) {
    return fx.call("Runtime.evaluate", params, fx.page_session);
}

fn expectCdpError(fx: *Fixture, params: []const u8, code: i64, message: []const u8) !void {
    const r = try evaluateOverCdp(fx, params);
    defer r.deinit();
    errdefer std.debug.print("{s} answered {f}\n", .{ params, std.json.fmt(r.value, .{}) });
    try testing.expectEqual(code, (cdp.at(r.value, "error.code") orelse return error.NoError).integer);
    try testing.expectEqualStrings(message, cdp.stringAt(r.value, "error.message").?);
}

fn expectCdpNumber(fx: *Fixture, params: []const u8, number: i64) !void {
    const r = try evaluateOverCdp(fx, params);
    defer r.deinit();
    errdefer std.debug.print("{s} answered {f}\n", .{ params, std.json.fmt(r.value, .{}) });
    try testing.expectEqual(number, (cdp.at(r.value, "result.result.value") orelse return error.NoValue).integer);
}

test "#708: Runtime.evaluate's timeout ends the script and not the wait for its promise, as in Chrome 160" {
    var gpa = fixture.LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    // The script: stopped, and the errors V8's inspector gives.
    try expectCdpError(&fx, "{\"expression\":\"for(;;);\",\"timeout\":40}", -32000, "Execution was terminated");
    try expectCdpError(&fx, "{\"expression\":\"for(;;);\",\"timeout\":40,\"awaitPromise\":true}", -32603, "Internal error");
    // Its promise: waited for past the timeout, whatever it takes.
    try expectCdpNumber(&fx, "{\"expression\":\"new Promise((r) => setTimeout(() => r(7), 100))\",\"timeout\":10,\"awaitPromise\":true}", 7);
    // One that never settles is never answered: by the time a later wait of
    // ten times its timeout has been, nothing has come.
    const never = try fx.sendOnly("Runtime.evaluate", "{\"expression\":\"new Promise(() => {})\",\"timeout\":10,\"awaitPromise\":true}", fx.page_session);
    try expectCdpNumber(&fx, "{\"expression\":\"new Promise((r) => setTimeout(() => r(8), 100))\",\"awaitPromise\":true}", 8);
    try testing.expect(!try fx.answered(never));
}

test "#708: Runtime.evaluate's timeout ends what an async function runs in the evaluation's own microtasks, as in Chrome 160" {
    var gpa = fixture.LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    // Stopped, and its promise never settles: no answer, and the page goes on.
    const stopped = try fx.sendOnly("Runtime.evaluate", "{\"expression\":\"(async () => { await 0; window.ran = 9; for (;;); })()\",\"timeout\":40,\"awaitPromise\":true}", fx.page_session);
    try expectCdpNumber(&fx, "{\"expression\":\"ran\"}", 9);
    try testing.expect(!try fx.answered(stopped));
}

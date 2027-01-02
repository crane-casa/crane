//! GitHub #708: how long an evaluation may take.
//!
//! - The MCP's evaluate_script takes a `timeout` in milliseconds for the
//!   whole evaluation, the wait for a promise it returns included. Past it
//!   the tool fails and names the limit; a script that still runs then is
//!   stopped, so the page answers the next call. 0, a negative number or none
//!   means the default. (chrome-devtools-mcp v1.13.0 has no such parameter:
//!   this one is Crane's, in the words of its other tools' `timeout`.)
//! - CDP Runtime.evaluate's `timeout`, against Chrome for Testing
//!   160.0.8195.19 (headless, macOS, raw CDP): it ends the script and is no
//!   limit on the wait `awaitPromise` asks for. The errors are V8's
//!   inspector's. (Chrome's also ends what an async function runs in the
//!   evaluation's own microtasks; Crane runs those after the command.)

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

/// The first timeout a test gives, in milliseconds, and the last. On a busy
/// machine the start of a script alone can take longer than the first, and
/// which of its two endings a call then has is right and not the one asked
/// about: so a test looks at how far the script got, and calls again with twice
/// the time until it got there. The last is a limit to give up at.
const first_timeout = 40;
const last_timeout = first_timeout << 9;

/// How an evaluation past its timeout ends.
const Ending = enum { still_running, not_settled };

/// evaluate_script with `rest` and a timeout of `ms`, which fails with one of
/// its two texts, to the letter.
fn endingAt(h: *Harness, rest: []const u8, ms: u32) !Ending {
    var with: [512]u8 = undefined;
    var arguments: [512]u8 = undefined;
    const r = try h.tool("evaluate_script", try onPage(&arguments, try std.fmt.bufPrint(&with, "{s},\"timeout\":{d}", .{ rest, ms })));
    try testing.expect(r.is_error);
    var buffer: [160]u8 = undefined;
    if (std.mem.eql(u8, r.text, try std.fmt.bufPrint(&buffer, "Error: Evaluation timed out: the script was still running after {d} ms and was stopped.", .{ms}))) return .still_running;
    testing.expectEqualStrings(try std.fmt.bufPrint(&buffer, "Error: Evaluation timed out: the promise the script returned did not settle within {d} ms.", .{ms}), r.text) catch |err| {
        std.debug.print("for {s}\n", .{rest});
        return err;
    };
    return .not_settled;
}

/// A script that returns a promise which never settles: the wait for it ends at
/// the timeout.
fn expectNotSettled(h: *Harness, rest: []const u8) !void {
    var ms: u32 = first_timeout;
    while (try endingAt(h, rest, ms) != .not_settled) {
        ms *= 2;
        if (ms > last_timeout) return error.ScriptNeverReturned;
    }
}

/// A script that sets `window.ran` to `mark` and then runs for ever: it is
/// stopped at the timeout, and the page answers the next call.
fn expectStopped(h: *Harness, rest: []const u8, mark: []const u8) !void {
    var buffer: [96]u8 = undefined;
    const got_there = try std.fmt.bufPrint(&buffer, "Script ran on page and returned:\n```json\n\"{s}\"\n```", .{mark});
    var ms: u32 = first_timeout;
    while (ms <= last_timeout) : (ms *= 2) {
        const ending = try endingAt(h, rest, ms);
        var arguments: [128]u8 = undefined;
        const r = try h.tool("evaluate_script", try onPage(&arguments, "\"function\":\"() => String(window.ran)\""));
        errdefer std.debug.print("the call after {s} was stopped at {d} ms: {s}\n", .{ rest, ms, r.text });
        try testing.expect(!r.is_error);
        if (!std.mem.eql(u8, r.text, got_there)) continue;
        // It was in its loop when the time was up.
        return testing.expectEqual(Ending.still_running, ending);
    }
    return error.ScriptNeverGotToItsLoop;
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
    try expectNotSettled(&h, "\"function\":\"() => new Promise(() => {})\"");
    try expectNotSettled(&h, "\"function\":\"new Promise(() => {})\",\"format\":\"script\"");
    // The page was not touched: what it ran goes on, and it answers.
    try expectGives(&h, "\"function\":\"() => { window.turns = 0; setInterval(() => turns++, 1); return new Promise((r) => setTimeout(() => r(turns > 0), 20)); }\"", "true");
    try expectNotSettled(&h, "\"function\":\"() => new Promise(() => {})\"");
    try expectGives(&h, "\"function\":\"() => { const before = turns; return new Promise((r) => setTimeout(() => r(turns > before), 20)); }\",\"timeout\":20000", "true");
}

test "#708: evaluate_script stops a script that still runs at its timeout, and the page answers the next call" {
    // (A job of a promise's that is to stop has as little time as it needs here.)
    var h: Harness = .{ .config = .{ .jobs_wait_ms = 50 } };
    try h.start();
    defer h.stop();
    try expectStopped(&h, "\"function\":\"() => { window.ran = 1; for (;;) (() => 0)(); }\"", "1");
    try expectStopped(&h, "\"function\":\"window.ran = 2; for (;;) (() => 0)();\",\"format\":\"script\"", "2");
    // A loop the function comes to after an await: the page is in it when the
    // promise's time is up, and would answer nothing more.
    try expectStopped(&h, "\"function\":\"async () => { await 0; window.ran = 3; for (;;) (() => 0)(); }\"", "3");
}

test "#708: evaluate_script within its timeout gives what it gives without one" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const Case = struct { arguments: []const u8, says: []const u8, is_error: bool = false };
    for ([_]Case{
        .{ .arguments = "\"function\":\"() => ({a: [1, null]})\"", .says = "{\"a\":[1,null]}" },
        .{ .arguments = "\"function\":\"async () => ({a: 2})\"", .says = "{\"a\":2}" },
        .{ .arguments = "\"function\":\"() => new Promise((r) => setTimeout(() => r('late'), 5))\"", .says = "\"late\"" },
        .{ .arguments = "\"function\":\"() => undefined\"", .says = "undefined" },
        .{ .arguments = "\"function\":\"() => { throw new TypeError('at once'); }\"", .says = "Error: at once", .is_error = true },
        .{ .arguments = "\"function\":\"async () => { await 0; throw new TypeError('later'); }\"", .says = "Error: later", .is_error = true },
        .{ .arguments = "\"function\":\"() => Promise.reject({code: 7})\"", .says = "Error: {\"code\":7}", .is_error = true },
        .{ .arguments = "\"function\":\"1 + 2\",\"format\":\"script\"", .says = "3" },
        .{ .arguments = "\"function\":\"({b: 1})\",\"format\":\"script\"", .says = "{\"b\":1}" },
        .{ .arguments = "\"function\":\"Promise.resolve({b: 2})\",\"format\":\"script\"", .says = "{\"b\":2}" },
        .{ .arguments = "\"function\":\"Promise.reject(new Error('no'))\",\"format\":\"script\"", .says = "Error: no", .is_error = true },
    }) |case| {
        errdefer std.debug.print("for {s}\n", .{case.arguments});
        var buffer: [512]u8 = undefined;
        const without = try h.tool("evaluate_script", try onPage(&buffer, case.arguments));
        try testing.expect(std.mem.indexOf(u8, without.text, case.says) != null);
        try testing.expectEqual(case.is_error, without.is_error);
        // 0 and less stand for the default, as for the other tools.
        for ([_][]const u8{ "20000", "0", "-1" }) |timeout| {
            var more: [512]u8 = undefined;
            const with = try h.tool("evaluate_script", try onPage(&buffer, try std.fmt.bufPrint(&more, "{s},\"timeout\":{s}", .{ case.arguments, timeout })));
            try testing.expectEqualStrings(without.text, with.text);
            try testing.expectEqual(case.is_error, with.is_error);
        }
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

/// Whether the answer to command `id`, among the queued messages, holds `text`.
fn answeredWith(fx: *Fixture, id: i64, text: []const u8) bool {
    var buffer: [32]u8 = undefined;
    const prefix = std.fmt.bufPrint(&buffer, "{{\"id\":{d},", .{id}) catch unreachable;
    for (fx.client.?.queued.items) |message| {
        if (std.mem.startsWith(u8, message, prefix)) return std.mem.indexOf(u8, message, text) != null;
    }
    return false;
}

test "#708: Runtime.evaluate's timeout ends the script and not the wait for its promise, as in Chrome 160" {
    var gpa = fixture.LeakChecked.init;
    defer testing.expectEqual(.ok, gpa.deinit()) catch {};
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    // The script: stopped, and the errors V8's inspector gives.
    try expectCdpError(&fx, "{\"expression\":\"for(;;);\",\"timeout\":40}", -32000, "Execution was terminated");
    try expectCdpError(&fx, "{\"expression\":\"for(;;);\",\"timeout\":40,\"awaitPromise\":true}", -32603, "Internal error");
    // Its promise: waited for past the timeout, whatever it takes. (With twice
    // the timeout again while the script itself, which returns the promise, does
    // not end within it.)
    var ms: u32 = 10;
    var params: [200]u8 = undefined;
    while (true) : (ms *= 2) {
        if (ms > last_timeout) return error.ScriptNeverReturned;
        const r = try evaluateOverCdp(&fx, try std.fmt.bufPrint(&params, "{{\"expression\":\"new Promise((r) => setTimeout(() => r(7), {d}))\",\"timeout\":{d},\"awaitPromise\":true}}", .{ 10 * ms, ms }));
        defer r.deinit();
        errdefer std.debug.print("with a timeout of {d}: {f}\n", .{ ms, std.json.fmt(r.value, .{}) });
        if (cdp.at(r.value, "error.code")) |code| {
            try testing.expectEqual(-32603, code.integer);
            continue;
        }
        try testing.expectEqual(7, (cdp.at(r.value, "result.result.value") orelse return error.NoValue).integer);
        break;
    }
    // One that never settles is never answered: by the time a later wait of
    // ten times its timeout has been, nothing has come.
    while (true) : (ms *= 2) {
        if (ms > last_timeout) return error.ScriptNeverReturned;
        const never = try fx.sendOnly("Runtime.evaluate", try std.fmt.bufPrint(&params, "{{\"expression\":\"new Promise(() => {{}})\",\"timeout\":{d},\"awaitPromise\":true}}", .{ms}), fx.page_session);
        try expectCdpNumber(&fx, try std.fmt.bufPrint(&params, "{{\"expression\":\"new Promise((r) => setTimeout(() => r(8), {d}))\",\"awaitPromise\":true}}", .{10 * ms}), 8);
        if (!try fx.answered(never)) break;
        // Its script was stopped before it had returned the promise.
        try testing.expect(answeredWith(&fx, never, "\"code\":-32603"));
    }
}

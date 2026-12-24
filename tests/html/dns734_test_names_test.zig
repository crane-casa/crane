//! A unit test's host names never reach the machine's resolver (GitHub #734).
//!
//! Tests name their pages http://<name>.test/ and load their markup
//! themselves, but the engine still fetches such a page's default
//! /favicon.ico after its load, and that looks the name up. A Browser's
//! virtual clock stands still while a fetch is in flight (EventLoop.
//! fastForwardToNextWakeUp), so on a machine whose DNS was slow a page timer
//! never came due, and nd2's tests of the documents' 10 s caches timed out.
//! The testing platform answers names under .test itself, at once: there is
//! no such host (src/platform/adapters/testing/host_lookup.c).
//!
//! The lookups are counted, not timed: a fast resolver hides the bug.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const engine = @import("engine");
const browser_mod = @import("browser");
const platform = @import("platform");

/// The answers and the counts are the testing platform's.
const is_testing = std.mem.eql(u8, platform.name, "testing");

fn truthy(browser: *browser_mod.Browser, source: []const u8) !bool {
    const held = try browser.evaluateScript(source);
    defer held.release();
    return engine.toBoolean(browser.getRealm() orelse return error.NoRealm, held.borrow());
}

fn pageLooksItsNameUp() !void {
    const before = platform.adapter.testNameLookups();
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .platform = .{ .virtual_clock = true, .random_seed = 1 } });
    defer browser.deinit();
    const url = "http://dns734.test/page.html";
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = url });
    // Until the page's icon fetch has asked for the name and ended.
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the end of the icon's fetch")) {
        const asked = platform.adapter.testNameLookups().asked != before.asked;
        if (asked and !browser.event_loop.?.hasPendingWork()) break;
        _ = try browser.runEventLoopBlocking(10);
    } else return error.TheIconFetchNeverEnded;
    const after = platform.adapter.testNameLookups();
    try testing.expectEqual(before.sent_to_system, after.sent_to_system);
    // With no fetch in flight the clock moves: a 10 s timer comes due.
    try page.runScript("globalThis.passed = false; setTimeout(() => { globalThis.passed = true; }, 10001);");
    _ = try browser.runEventLoopBlocking(10_000);
    try testing.expect(try truthy(browser, "globalThis.passed"));
}

test "dns734: a page at a .test address asks the platform for its host, never the machine's resolver" {
    if (comptime !is_testing) return error.SkipZigTest;
    const Run = struct {
        fn run(failure: *?anyerror) void {
            pageLooksItsNameUp() catch |err| {
                failure.* = err;
            };
        }
    };
    var failure: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, Run.run, .{&failure});
    thread.join();
    if (failure) |err| return err;
}

/// `name` looked up; `numeric` (AI_NUMERICHOST) asks no server, whoever
/// answers.
fn lookUp(name: [*:0]const u8, numeric: bool) std.c.EAI {
    var hints = std.mem.zeroes(std.c.addrinfo);
    hints.flags.NUMERICHOST = numeric;
    var result: ?*std.c.addrinfo = null;
    const answer = std.c.getaddrinfo(name, null, &hints, &result);
    if (result) |list| std.c.freeaddrinfo(list);
    return answer;
}

const found: std.c.EAI = @fromBackingInt(@intCast(0));

test "dns734: the names answered are test and those under it, in any case, with or without the final dot" {
    if (comptime !is_testing) return error.SkipZigTest;
    const start = platform.adapter.testNameLookups();
    for ([_][*:0]const u8{ "test", "test.", "a.test", "a.b.TEST", "a.Test." }) |name| {
        try testing.expectEqual(std.c.EAI.NONAME, lookUp(name, false));
    }
    const named = platform.adapter.testNameLookups();
    try testing.expectEqual(start.asked + 5, named.asked);
    try testing.expectEqual(start.sent_to_system, named.sent_to_system);
    // Every other name is the system's to answer.
    for ([_][*:0]const u8{ "attest", "test.localhost", "a-test", "." }) |name| _ = lookUp(name, true);
    // It does answer: an address, and the machine's own name for itself.
    try testing.expectEqual(found, lookUp("127.0.0.1", true));
    try testing.expectEqual(found, lookUp("localhost", false));
    try testing.expectEqual(named, platform.adapter.testNameLookups());
}

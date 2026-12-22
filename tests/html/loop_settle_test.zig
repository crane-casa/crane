//! `loop_settle.settle` says so when the loop never went idle (GitHub #782):
//! a test that left something running - a worker, an interval - waited the
//! whole 120-second net and passed.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");

const Browser = browser_mod.Browser;
const page_url = "http://loop-settle.test/page.html";

/// A limit for a loop that is known to have work left when it is reached.
const short_ms = 20;

fn truthy(browser: *Browser, source: []const u8) !bool {
    const held = try browser.evaluateScript(source);
    defer held.release();
    const realm = browser.getRealm() orelse return error.NoRealm;
    return engine.toBoolean(realm, held.borrow());
}

fn pageOf(browser: *Browser, html: []const u8) !void {
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(html, .{ .base_url = page_url });
}

test "a page whose worker still runs does not settle, and settles once the worker has ended" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try pageOf(browser, "<!doctype html><script>const worker = new Worker(URL.createObjectURL(new Blob(['onmessage = () => {};'])));</script>");
    try testing.expectError(error.LoopNeverIdle, loop_settle.settleWithin(browser, short_ms));
    try testing.expect(try truthy(browser, "worker.terminate(); true"));
    try loop_settle.settle(browser);
}

test "a page with an interval does not settle, and settles once it is cleared" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try pageOf(browser, "<!doctype html><script>var ticks = 0; const id = setInterval(() => { ticks++; }, 1);</script>");
    try testing.expectError(error.LoopNeverIdle, loop_settle.settleWithin(browser, short_ms));
    try testing.expect(try truthy(browser, "clearInterval(id); true"));
    try loop_settle.settle(browser);
}

test "a page with a timer to run settles when it has run" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try pageOf(browser, "<!doctype html><script>var ran = 0; setTimeout(() => { ran = 1; setTimeout(() => { ran = 2; }, 5); }, 5);</script>");
    try loop_settle.settle(browser);
    try testing.expect(try truthy(browser, "ran === 2"));
}

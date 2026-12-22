//! natural_collection.zig's `collectByAllocating()` ends by its own
//! allocation, however far away the engine has put its next full collection
//! (GitHub #754).
//!
//! The live objects here are what put it far away: V8 sets its limit from the
//! heap the last full collection kept (natural_collection.zig says how).
//! Beside 64 MiB of them the loop this helper replaced, which dropped each
//! buffer at once, never reached it, on an idle host too.
//!
//! tests/html is one executable: the engine may already be started.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const natural_collection = @import("natural_collection.zig");

const page_url = "http://evt657-natural-collection.test/page.html";

test "allocating makes the engine collect fully, call after call, on a page that keeps many objects" {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    // BORROWED by the realm until the Browser ends: it goes after it.
    var probes: natural_collection.Probes = .{};
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML("<!doctype html><script>" ++ natural_collection.script ++ "</script>", .{ .base_url = page_url });
    try loop_settle.settle(browser);
    try probes.define(browser.getRealm() orelse return error.NoRealm);
    // 1,024 arrays of 16,384 elements, each 64 KiB of the engine's heap.
    const got = try context.evaluateScriptToString(
        \\globalThis.live = Array.from({ length: 1024 }, (_, k) => new Array(1 << 14).fill({ k }));
        \\const seen = [];
        \\for (let i = 0; i < 4; i++) seen.push(collectByAllocating() >= 2);
        \\seen.join() + ':' + live[1023][5].k;
    , testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("true,true,true,true:1023", got);
}

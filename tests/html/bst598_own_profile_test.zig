//! A test's page is in a browser as the released one is, whose hosts give each Browser a Profile: a Browser that is given none has one of its own (GitHub
//! #1823). The databases, caches, cookies, storage, shared workers and service workers are the Profile's then, in a heap of its own, and a block that goes back
//! to the wrong one of the two ends the test (runtime/heap). With one allocator on both sides no test of a page saw it (#1811, #1821, #1832).
const std = @import("std");
const browser_mod = @import("browser");

const testing = std.testing;

fn expectOfAProfile(browser: *browser_mod.Browser) !void {
    const profile = browser.config.profile orelse return error.NoProfile;
    try testing.expectEqual(profile.scope, browser.scope.profile.?);
    try testing.expect(profile.scope != browser.scope and profile.scope.heap != null and profile.scope.heap != browser.scope.heap);
}

test "a Browser that a test gives no Profile is of one, its own" {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try expectOfAProfile(browser);
}

test "a Browser on a thread of its own is of a Profile too" {
    const Look = struct {
        found: anyerror!void = error.NeverRun,
        fn run(context: ?*anyopaque, browser: *browser_mod.Browser) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.found = expectOfAProfile(browser);
        }
    };
    const host = try browser_mod.BrowserHost.start(testing.allocator, .{ .snapshot_path = "" });
    defer host.stop();
    var look: Look = .{};
    try host.call(&look, Look.run);
    try look.found;
}

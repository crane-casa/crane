//! A Profile watches the system's memory for all its Browsers: what it hears, each of them does. Each had a watch of its own beside the Profile's, on Linux a
//! thread that opens twelve files every five seconds, and there is a Browser for each tab.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const Profile = browser_mod.Profile;

fn expectSaid(browser: *Browser, expression: []const u8, want: []const u8) !void {
    const got = try browser.current_context.?.evaluateScriptToString(expression, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

/// `browser` answers critical pressure: a full collection, which takes what nothing holds.
fn expectAnswer(profile: *Profile, browser: *Browser) !void {
    try expectSaid(browser, "globalThis.loose = new WeakRef({}); 'ok'", "ok");
    _ = try browser.runEventLoopBlocking(20);
    try expectSaid(browser, "String(loose.deref() !== undefined)", "true");
    profile.simulatePressure(.critical);
    const waiting: give_up.Deadline = .default();
    while (true) {
        _ = try browser.runEventLoopBlocking(20);
        const got = try browser.current_context.?.evaluateScriptToString("String(loose.deref() === undefined)", testing.allocator);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        if (!waiting.on("the collection of critical memory pressure")) return error.TheBrowserDidNotHear;
    }
}

test "a Browser hears from its Profile that the memory runs short, and its Profile has nobody to tell once it has gone" {
    const profile = try Profile.create(testing.allocator, .{ .watches_memory = false });
    defer profile.release();
    for (0..2) |_| {
        const browser = try Browser.init(testing.allocator, .{ .profile = profile });
        defer browser.deinit();
        _ = try browser.createTab(.{});
        try expectAnswer(profile, browser);
    }
    // (The Profile's end would find a hearer that is left: ProfileThread.deinit.)
    profile.simulatePressure(.critical);
}

//! A Profile watches the system's memory for all its Browsers: what it hears, each of them does. Each had a watch of its own beside the Profile's, on Linux a
//! thread that opens twelve files every five seconds, and there is a Browser for each tab.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const give_up = @import("give_up");
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const Profile = browser_mod.Profile;

fn fullCollections() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, "full_gc_count")) return c.value;
    return error.CounterMissing;
}

/// `browser` answers critical pressure, which is a full collection.
fn expectAnswer(profile: *Profile, browser: *Browser) !void {
    const before = try fullCollections();
    profile.simulatePressure(.critical);
    const waiting: give_up.Deadline = .default();
    while (try fullCollections() == before) {
        if (!waiting.on("the collection of critical memory pressure")) return error.TheBrowserDidNotHear;
        _ = try browser.runEventLoopBlocking(20);
    }
}

test "a Browser hears from its Profile that the memory runs short, and nothing more once it has gone" {
    const profile = try Profile.create(testing.allocator, .{ .watches_memory = false });
    defer profile.release();
    for (0..2) |_| {
        const browser = try Browser.init(testing.allocator, .{ .profile = profile });
        defer browser.deinit();
        _ = try browser.createTab(.{});
        try expectAnswer(profile, browser);
    }
    // Nobody is there to hear it.
    const before = try fullCollections();
    profile.simulatePressure(.critical);
    try testing.expectEqual(before, try fullCollections());
}

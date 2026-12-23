//! What a Browser keeps for each navigable goes with it, whichever way it
//! goes (GitHub #893): its network idleness, which each request looks through,
//! its isolated worlds, which each of CDP's Page.createIsolatedWorld looks
//! through, and what a served Browser's side keeps. The frames of a page that
//! was left stayed on every one of these lists until the Browser's end.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const isolated_worlds = browser_mod.isolated_worlds;

fn until(browser: *browser_mod.Browser, condition: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
        const page = browser.current_context orelse return error.NoPage;
        const result = try page.evaluateScriptToString(condition, testing.allocator);
        defer testing.allocator.free(result);
        if (std.mem.eql(u8, result, "true")) return;
        _ = try browser.runEventLoopBlocking(10);
    }
    std.debug.print("never true: {s}\n", .{condition});
    return error.ConditionNeverMet;
}

fn leftFrames(failure: *?anyerror) void {
    run() catch |err| {
        failure.* = err;
    };
}

fn run() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .back_forward_cache_size = 1 });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const frames = "<iframe srcdoc=one></iframe><iframe srcdoc=two></iframe><iframe srcdoc=\"<iframe srcdoc=three></iframe>\"></iframe>";
    for (0..6) |i| {
        var buffer: [256]u8 = undefined;
        const url = try std.fmt.bufPrint(&buffer, "http://example.test/{d}", .{i});
        try browser.current_context.?.loadHTML("<!doctype html><script>loaded = false; onload = () => { loaded = true; }</script>" ++ frames, .{ .base_url = url });
        try until(browser, try std.fmt.bufPrint(buffer[url.len..], "location.href === '{s}' && loaded", .{url}));
        // A world in each navigable there is now, as a client makes them.
        const page = browser.current_context.?;
        try worldIn(page.browsing_context.?);
    }
    // The page that is shown and the one that is kept, each with its four
    // frames.
    const waiting: give_up.Deadline = .default();
    while (waiting.on("browser.network_idleness.frames.items.len <= 1 + 2 * 4")) {
        if (browser.network_idleness.frames.items.len <= 1 + 2 * 4) break;
        _ = try browser.runEventLoopBlocking(10);
    }
    try testing.expectEqual(1 + 2 * 4, browser.network_idleness.frames.items.len);
    try testing.expectEqual(1 + 2 * 4, isolated_worlds.existing(browser.scope).?.worlds.items.len);
}

fn worldIn(bc: anytype) !void {
    const window: *@import("runtime").Instance = @ptrCast(@alignCast(bc.getActiveWindow() orelse return error.NoWindow));
    _ = try isolated_worlds.createIsolatedWorld(window.ctx, bc.id, "w", false);
    for (bc.children.items) |child| try worldIn(child);
}

test "a Browser keeps nothing for the frames of the pages that it has left" {
    var failure: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, leftFrames, .{&failure});
    thread.join();
    if (failure) |err| return err;
}

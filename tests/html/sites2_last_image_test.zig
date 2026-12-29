//! What a page has last, behind a script file, is asked for once (GitHub #2268).
//!
//! While the script holds the parser up, the files behind it are asked for ahead (HTML 13.2.8), and each element takes the answer that is there for it. An image
//! asks in a microtask (4.8.4.3.5, step 8). Where it was the last thing in the page, the parse ended in the same task, and what no element had taken by then was
//! let go of before that microtask ran: so a counting pixel, whose response may not be kept, was asked for again, and its server counted two visits.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;
const http = @import("module1_http_server.zig");
const helpers = @import("edges_node_holders_helpers.zig");

const pixel = "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\nIDATx\x9cc\x00\x01\x00\x00\x05\x00\x01\r\n-\xb4\x00\x00\x00\x00IEND\xaeB`\x82";

/// Each ends its page, and has the one file `/last<n>`.
const ends = [_][]const u8{
    "<img src=/last0>",
    "<p>x</p><img src=/last1>\n</body></html>\n",
    "<picture><source srcset='/last2 1x'><img src=/other></picture>",
    "<input type=image src=/last3>",
    "<img srcset='/last4 1x, /other 9x'>",
    "<img src=/last5><script>globalThis.x = 1</script>",
    "<img src=/last6><script src=/after></script>",
    "<input src=/last7 type=image>",
};

const routes = made: {
    var all: [3 * ends.len + 2]http.Route = undefined;
    for (ends, 0..) |end, i| {
        all[3 * i] = .{ .path = std.fmt.comptimePrint("/page{d}", .{i}), .content_type = "text/html", .body = std.fmt.comptimePrint("<!doctype html><title>x</title><script src=/slow{d}></script>{s}", .{ i, end }) };
        // (Every response of the server's but a page's says no-store.)
        all[3 * i + 1] = .{ .path = std.fmt.comptimePrint("/slow{d}", .{i}), .body = "globalThis.ran = 1;", .held = true };
        all[3 * i + 2] = .{ .path = std.fmt.comptimePrint("/last{d}", .{i}), .content_type = "image/png", .body = pixel };
    }
    all[3 * ends.len] = .{ .path = "/other", .content_type = "image/png", .body = pixel };
    all[3 * ends.len + 1] = .{ .path = "/after" };
    break :made all;
};

fn askedOnce() !void {
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var proxy: [64]u8 = undefined;
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy), .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigateWithOptions("http://last.test/", .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = "http://last.test/" });
    var failed: usize = 0;
    for (ends, 0..) |end, i| {
        var buffer: [256]u8 = undefined;
        try page.runScript(try std.fmt.bufPrint(&buffer, "globalThis.loaded = 0; {{ const frame = document.createElement('iframe'); frame.onload = () => {{ loaded = 1; }}; frame.src = '/page{d}'; document.body.replaceChildren(frame); }}", .{i}));
        var name: [16]u8 = undefined;
        const last = try std.fmt.bufPrint(&name, "/last{d}", .{i});
        // It is asked for while the script is awaited, and answered.
        const ahead: give_up.Deadline = .default();
        while (server.answered(last) == 0) {
            if (!ahead.on(last)) return error.NotAskedAhead;
            _ = try browser.runEventLoopBlocking(10);
        }
        var script: [16]u8 = undefined;
        server.release(try std.fmt.bufPrint(&script, "/slow{d}", .{i}));
        const loading: give_up.Deadline = .default();
        while (true) {
            const loaded = try page.evaluateScriptToString("loaded", testing.allocator);
            defer testing.allocator.free(loaded);
            if (std.mem.eql(u8, loaded, "1")) break;
            if (!loading.on("the frame's load event")) return error.NotLoaded;
            _ = try browser.runEventLoopBlocking(10);
        }
        // The load event waits for the image, so whoever asks for it has asked by now.
        if (server.count(last) == 1) continue;
        failed += 1;
        std.debug.print("asked for {d} times: {s}\n", .{ server.count(last), end });
    }
    try testing.expectEqual(@as(usize, 0), failed);
    try testing.expectEqual(@as(u32, 0), server.count("/other"));
}

test "a file that the last element of a page has, behind a script file, is asked for once" {
    try helpers.onFreshThread(askedOnce);
}

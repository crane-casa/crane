//! A client that connects to drive the browser will most likely open an https page: the platform's trust store is read from then on, and a program that only asks for
//! /json/version, or that no client has come to, does without (src/fetch/network/trust_ahead.zig; macOS takes 70 to 130 ms for it, once for the process).

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const devtools = @import("devtools");
const network = @import("fetch").network;
const BrowserHost = @import("browser").BrowserHost;
const cdp = @import("cdp_client.zig");

const System = struct {
    // process-wide: a test's; `SystemRoots.read` has no context, as darwin's reader needs none
    var reads: std.atomic.Value(u32) = .init(0);

    fn read(arena: std.mem.Allocator) error{OutOfMemory}![]const platform.adapter.ListedCertificate {
        _ = .{ arena, reads.fetchAdd(1, .acq_rel) };
        return &.{};
    }
};

test "the first client has the platform's trust store read ahead; a server that nobody drives leaves it unread" {
    if (platform.capabilities.system_trust_store == .unsupported) return error.SkipZigTest;
    var roots: platform.adapter.SystemRoots = .{ .read = System.read };
    defer roots.arena.deinit();
    System.reads.store(0, .release);
    platform.adapter.setSystemRoots(&roots);
    defer platform.adapter.setSystemRoots(null);

    const host = try BrowserHost.start(testing.allocator, .{});
    defer host.stop();
    const server = try devtools.Server.start(testing.allocator, .{ .port = 0, .default_host = host });
    defer server.stop();
    defer network.trust_ahead.settle();

    var version = try cdp.httpGet(testing.allocator, server.port, "/json/version", &.{});
    version.deinit();
    network.trust_ahead.settle();
    try testing.expectEqual(@as(u32, 0), System.reads.load(.acquire));

    var path_buffer: [96]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "/devtools/browser/{s}", .{server.browser_id.slice()});
    for (0..2) |_| {
        const client = try cdp.Client.openWebSocket(testing.allocator, server.port, path, null);
        defer client.close();
        try testing.expectEqual(@as(u16, 101), client.upgrade_status);
        (try client.call("Browser.getVersion", "{}", "")).deinit();
        network.trust_ahead.settle();
        try testing.expectEqual(@as(u32, 1), System.reads.load(.acquire));
    }
}

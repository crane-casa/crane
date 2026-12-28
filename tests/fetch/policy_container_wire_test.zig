//! A policy container as another process has it (src/fetch/internal/policy_container_wire.zig; GitHub #691): as a clone of it, whatever its response said.

const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const ipc = @import("ipc");
const PolicyContainer = fetch.internal.PolicyContainer;
const WirePolicyContainer = fetch.internal.WirePolicyContainer;

test "a policy container crosses as its clone" {
    const allocator = testing.allocator;
    var said = try PolicyContainer.fromResponseHeaders(allocator, .{
        .url = "https://site.test:8443/page",
        .csp = "default-src 'self' https://*.cdn.test; script-src 'nonce-abc' 'strict-dynamic'; upgrade-insecure-requests, img-src 'none'",
        .csp_report_only = "connect-src 'self'; report-uri /r",
        .referrer_policy = "same-origin",
        .integrity_policy = "blocked-destinations=(script), endpoints=(a b)",
        .integrity_policy_report_only = "blocked-destinations=(style)",
        .coep = "require-corp; report-to=\"coep\"",
        .environment_secure = true,
        .address_space = .local,
    });
    defer said.deinit();
    said.inherited_upgrade_insecure_requests = true;
    var clone = try said.clone(allocator);
    defer clone.deinit();
    var new: PolicyContainer = .init(allocator);
    defer new.deinit();

    for ([_]*const PolicyContainer{ &clone, &new, &PolicyContainer.unavailable }) |container| {
        const bytes = bytes: {
            var arena: std.heap.ArenaAllocator = .init(allocator);
            defer arena.deinit();
            break :bytes try ipc.wire.encode(allocator, WirePolicyContainer, try .of(arena.allocator(), container));
        };
        defer allocator.free(bytes);
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        const heard = try ipc.wire.decode(bytes, arena.allocator(), WirePolicyContainer);
        var made = try heard.make(allocator);
        defer made.deinit();
        // What it says of itself is what the first one said.
        const again = try ipc.wire.encode(allocator, WirePolicyContainer, try .of(arena.allocator(), &made));
        defer allocator.free(again);
        try testing.expectEqualSlices(u8, bytes, again);
        try testing.expectEqual(container.csp_list.unenforceable, made.csp_list.unenforceable);
        try testing.expectEqual(container.upgradesInsecureRequests(), made.upgradesInsecureRequests());
    }
}

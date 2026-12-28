//! What a response says of the connection that it came over, for a DevTools client (GitHub #1302): the server's address, the connection's number,
//! the size of its head, and the server's certificate, for a request that asks for it. What a client is told of them is in
//! tests/devtools/cmds1_connection_events_test.zig.

const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const kit = @import("kit_curl_share");
const tls = @import("spin1_tls_server.zig");

const network = fetch.network;

test "a response that a client watches says who its server is" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    try network.globalInit();
    defer network.globalCleanup();
    const server = try tls.Server.start(testing.allocator, .{ .protocols = .http1_only, .body_len = 3 });
    defer server.deinit();
    const backend = try network.LibcurlBackend.init(testing.allocator);
    defer backend.deinit();
    var url_buffer: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buffer, "https://localhost:{d}/", .{server.port});
    for ([_]bool{ true, false }) |tells| {
        const request: network.NetworkRequest = .{ .url = url, .method = "GET", .headers = &.{}, .body = null, .tells_certificate = tells };
        var response = try backend.getBackend().send(testing.allocator, &request, &.{ .cert_options = .{ .verify_peer = false, .verify_host = false } });
        defer response.deinit();
        try testing.expectEqual(200, response.status);
        try testing.expectEqual(server.port, response.remote_port.?);
        try testing.expect(response.connection_id >= 0);
        try testing.expect(response.head_size > "HTTP/1.1 200\r\n\r\n".len);
        if (!tells) {
            try testing.expectEqual(null, response.certificate);
            continue;
        }
        const its = response.certificate.?;
        try testing.expectEqualStrings("TLS 1.3", its.protocol);
        try testing.expect(std.mem.endsWith(u8, its.cipher, "_GCM") or std.mem.eql(u8, its.cipher, "CHACHA20_POLY1305"));
        try testing.expectEqualStrings("", its.key_exchange);
        try testing.expect(its.group.len != 0);
        try testing.expectEqualStrings("localhost", its.subject);
        try testing.expectEqualStrings("net2 HTTP2 Test Root", its.issuer);
        try testing.expectEqual(2, its.names.len);
        try testing.expectEqualStrings("localhost", its.names[0]);
        try testing.expectEqualStrings("127.0.0.1", its.names[1]);
        // December 5, 2026, and November 11, 2126, at 23:12:36.
        try testing.expectEqual(1_796_512_356, its.valid_from);
        try testing.expectEqual(4_950_112_356, its.valid_to);
        try testing.expect(its.signature_algorithm != 0);
        try testing.expect(!its.encrypted_hello);
    }
}

test "a cipher suite's parts" {
    for ([_][4][]const u8{
        .{ "TLS_AES_256_GCM_SHA384", "", "AES_256_GCM", "" },
        .{ "TLS_CHACHA20_POLY1305_SHA256", "", "CHACHA20_POLY1305", "" },
        .{ "TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256", "ECDHE_RSA", "AES_128_GCM", "" },
        .{ "TLS_ECDHE_ECDSA_WITH_AES_128_CBC_SHA", "ECDHE_ECDSA", "AES_128_CBC", "HMAC-SHA1" },
        .{ "TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256", "ECDHE_RSA", "CHACHA20_POLY1305", "" },
    }) |case| {
        const suite: kit.tls_session.Suite = .of(case[0]);
        try testing.expectEqualStrings(case[1], suite.key_exchange);
        try testing.expectEqualStrings(case[2], suite.cipher);
        try testing.expectEqualStrings(case[3], suite.mac);
    }
}

//! A certificate whose public key is on Chrome's list of refused keys is not
//! trusted, whoever says that it is (GitHub #1609). Chrome asks its list of
//! every certificate of a path, the trust anchor and the server's own too
//! (CheckChainRevocationUsingCRLSet, net/cert/internal/revocation_checker.cc,
//! over the keys that a CRLSet has built in: net/cert/crl_set.cc `Parse`).
//!
//! Fixtures: tests/fetch/fixtures/refused_keys/, two public certificates of the
//! list, and Crane's own of tests/fetch/fixtures/boringssl1/ (a README in each).

const std = @import("std");
const testing = std.testing;
const kit = @import("kit_curl_share");
const tls12 = @import("tls1_tls12_server.zig");
const trust = kit.trust;

const listed = [_][]const u8{
    "tests/fetch/fixtures/refused_keys/qaznet-root.pem",
    "tests/fetch/fixtures/refused_keys/wosign-ecc-root.pem",
};
const own = "tests/fetch/fixtures/boringssl1/";

/// What kit/curl's verifier says of the root at `path` as the one certificate
/// that is trusted and as the server's own: the path is that certificate twice.
fn ofItself(path: []const u8) !trust.Verdict {
    const der = try tls12.derOf(testing.allocator, path);
    defer testing.allocator.free(der);
    const anchors = trust.Anchors.fromDer(testing.allocator, &.{der}, &.{}) orelse return error.NoAnchors;
    defer anchors.destroy();
    return trust.verifyChain(anchors, &.{der}, "");
}

test "a certificate whose key is on the list of refused keys is not trusted, though the user's own settings trust it" {
    if (!trust.enabled) return error.SkipZigTest;
    // A root on no list is trusted in this way.
    try testing.expectEqual(trust.Verdict.trusted, try ofItself(own ++ "root.pem"));
    for (listed) |path| {
        const said = try ofItself(path);
        if (said != .trusted) continue;
        std.debug.print("{s} is trusted\n", .{path});
        return error.TestUnexpectedResult;
    }
}

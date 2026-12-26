//! A certificate whose public key is on the list of refused keys is not trusted,
//! whoever says that it is (GitHub #1609). All browsers refuse such certificates:
//! - Chrome 160 has this very list in the program and asks it of every
//!   certificate of a path, the trust anchor and the server's own too
//!   (net/cert/internal/revocation_checker.cc CheckChainRevocationUsingCRLSet).
//! - Firefox asks OneCRL of every certificate, the trust anchor too and before it
//!   looks whether the user trusts it: 947 entries in the program, nearly all of
//!   them one certificate and not a key (read in the source of 164,
//!   security/certverifier/NSSCertDBTrustDomain.cpp GetCertTrust).
//! - Safari leaves it to macOS, whose verifier has a database of its own: asked on
//!   macOS 27.3 about one certificate of the list, it says that it is revoked.
//!
//! Fixtures: tests/fetch/fixtures/refused_keys/, two public certificates of the
//! list, and Crane's own of tests/fetch/fixtures/boringssl1/ and tls1/ (a README in
//! each).

const std = @import("std");
const testing = std.testing;
const kit = @import("kit_curl_share");
const fetch = @import("fetch");
const curl = fetch.network.curl_ffi;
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

/// The SHA-256 of the SubjectPublicKeyInfo of the certificate at `path`: a key
/// as the list has it.
fn keyOf(path: []const u8) ![32]u8 {
    const c = trust.boringssl;
    const der = try tls12.derOf(testing.allocator, path);
    defer testing.allocator.free(der);
    var at: [*c]const u8 = der.ptr;
    const certificate = c.d2i_X509(null, &at, @intCast(der.len)) orelse return error.BadCertificate;
    defer c.X509_free(certificate);
    var info: [*c]u8 = null;
    const len = c.i2d_X509_PUBKEY(c.X509_get_X509_PUBKEY(certificate), &info);
    if (len <= 0) return error.BadCertificate;
    defer c.OPENSSL_free(info);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(info[0..@intCast(len)], &digest, .{});
    return digest;
}

const root = own ++ "root.pem";
const other_root = own ++ "untrusted-root.pem";
const by_root = own ++ "inter-from-root.pem";
const by_other_root = own ++ "inter-from-untrusted.pem";
const leaf = own ++ "leaf.pem";

/// What the verifier says of `presented` for the leaf's name, where the roots
/// `trusted` are trusted and the keys of the certificates `refused` are not.
fn verdictOf(presented: []const []const u8, trusted: []const []const u8, refused: []const []const u8) !trust.Verdict {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const chain = try a.alloc([]const u8, presented.len);
    for (chain, presented) |*der, path| der.* = try tls12.derOf(a, path);
    const roots = try a.alloc([]const u8, trusted.len);
    for (roots, trusted) |*der, path| der.* = try tls12.derOf(a, path);
    const keys = try a.alloc([32]u8, refused.len);
    for (keys, refused) |*key, path| key.* = try keyOf(path);
    const anchors = trust.Anchors.fromDer(testing.allocator, roots, &.{}) orelse return error.NoAnchors;
    defer anchors.destroy();
    anchors.refused_keys = keys;
    return trust.verifyChain(anchors, chain, "chrome-verify.test");
}

test "a refused key ends a path wherever it stands: in the root, in between, and in the server's own certificate" {
    if (!trust.enabled) return error.SkipZigTest;
    const path = [_][]const u8{ leaf, by_root };
    try testing.expectEqual(trust.Verdict.trusted, try verdictOf(&path, &.{root}, &.{}));
    for ([_][]const u8{ root, by_root, leaf }) |refused|
        try testing.expectEqual(trust.Verdict.refused_key, try verdictOf(&path, &.{root}, &.{refused}));
    // A key that is on the list and on no certificate of the path is nobody's concern.
    try testing.expectEqual(trust.Verdict.trusted, try verdictOf(&path, &.{root}, &.{other_root}));
}

test "a path with a refused key is left for the next one: two roots have signed one key in between" {
    if (!trust.enabled) return error.SkipZigTest;
    const both = [_][]const u8{ root, other_root };
    for ([_][]const []const u8{ &.{ leaf, by_other_root, by_root }, &.{ leaf, by_root, by_other_root } }) |presented| {
        // Either root alone will do ...
        try testing.expectEqual(trust.Verdict.trusted, try verdictOf(presented, &both, &.{other_root}));
        try testing.expectEqual(trust.Verdict.trusted, try verdictOf(presented, &both, &.{root}));
        // ... and where both keys are refused there is no other path.
        try testing.expectEqual(trust.Verdict.refused_key, try verdictOf(presented, &both, &both));
        // The key in between is the same on both ways.
        try testing.expectEqual(trust.Verdict.refused_key, try verdictOf(presented, &both, &.{by_root}));
    }
}

/// A GET, with the options that all of Crane's connections have, from a server
/// on this machine whose certificate comes from an intermediate, by a Browser
/// that trusts the root and refuses the keys of the certificates `refused`.
fn get(refused: []const []const u8) !tls12.Fetched {
    const dir = "tests/fetch/fixtures/tls1/";
    try fetch.network.globalInit();
    defer fetch.network.globalCleanup();
    const server = try tls12.Server.start(testing.allocator, .{
        .chain_pem_paths = &.{ dir ++ "leaf2.pem", dir ++ "inter.pem" },
        .key_pem_path = dir ++ "leaf2.key",
        .scheme = .rsa_pkcs1_sha256,
    });
    defer server.deinit();
    var store: trust.Store = .init(testing.allocator);
    defer store.deinit();
    var keys: [2][32]u8 = undefined;
    for (keys[0..refused.len], refused) |*key, name| key.* = try keyOf(name);
    const anchors = store.anchorsFor(dir ++ "root.pem") orelse return error.NoAnchors;
    anchors.refused_keys = keys[0..refused.len];
    return tls12.get(server.port, &store, dir ++ "root.pem");
}

test "a connection to a server whose certificates have a refused key ends in the handshake" {
    if (!trust.enabled) return error.SkipZigTest;
    const loaded = try get(&.{});
    try testing.expectEqual(@as(curl.CURLcode, curl.CURLE_OK), loaded.code);
    try testing.expectEqualStrings("tls1 ok", loaded.text());
    for ([_][]const u8{ "root.pem", "inter.pem", "leaf2.pem" }) |name| {
        var buffer: [64]u8 = undefined;
        const refused = try get(&.{try std.fmt.bufPrint(&buffer, "tests/fetch/fixtures/tls1/{s}", .{name})});
        try testing.expectEqual(@as(curl.CURLcode, curl.CURLE_PEER_FAILED_VERIFICATION), refused.code);
        try testing.expectEqualStrings("", refused.text());
    }
}

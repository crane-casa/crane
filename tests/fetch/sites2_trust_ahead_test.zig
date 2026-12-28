//! The roots that come with macOS are read once for the process, and before a handshake needs them.
//!
//! macOS takes 74 ms to list the 147 roots of its own trust settings domain on an M4 Pro, 123 on an M2, and as long again whenever it is asked. A Browser read them
//! at its first TLS handshake, on its network thread: every browser context's first https page came that much later (148 to 164 ms from the ask to `load` for a page
//! that takes 7 the second time), and no other connection of the Browser moved meanwhile.
//!
//! Through the testing platform's controls: its fake trust store beside a fake of the system's own domain, read as darwin reads macOS's
//! (platform.adapter.setSystemRoots; kit/curl/system_trust.zig SystemRoots).

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const fetch = @import("fetch");
const kit = @import("kit_curl_share");
const curl = fetch.network.curl_ffi;
const tls12 = @import("tls1_tls12_server.zig");

const root_pem = "tests/fetch/fixtures/tls1/root.pem";
const leaf_pem = "tests/fetch/fixtures/tls1/leaf.pem";
const leaf_key = "tests/fetch/fixtures/tls1/leaf.key";
const unrelated_pem = "tests/fetch/fixtures/trust_store/ca.pem";

const Entry = platform.adapter.TrustEntry;
const Listed = platform.adapter.ListedCertificate;

/// The system's own domain, with the one root that signed the server's certificate in it.
const System = struct {
    roots: platform.adapter.SystemRoots = .{ .read = read },

    // process-wide: a test's, one at a time; `SystemRoots.read` has no context, as darwin's reader needs none
    var der: []const u8 = &.{};
    // process-wide: as `der`; how often it was read, and by which thread the last time
    var reads: std.atomic.Value(u32) = .init(0);
    // process-wide: as `der`
    var read_by: std.atomic.Value(usize) = .init(0);

    fn read(arena: std.mem.Allocator) error{OutOfMemory}![]const Listed {
        _ = reads.fetchAdd(1, .acq_rel);
        read_by.store(platform.currentThreadToken(), .release);
        const listed = try arena.alloc(Listed, 1);
        // No settings: "always trust", for a root.
        listed[0] = .{ .der = try arena.dupe(u8, der), .self_issued = true, .settings = &.{} };
        return listed;
    }

    fn install(self: *System) !void {
        try fetch.network.globalInit();
        errdefer fetch.network.globalCleanup();
        der = try tls12.derOf(testing.allocator, root_pem);
        reads.store(0, .release);
        platform.adapter.setSystemRoots(&self.roots);
    }

    fn remove(self: *System) void {
        // Joins the reader's thread.
        fetch.network.globalCleanup();
        platform.adapter.setSystemRoots(null);
        self.roots.arena.deinit();
        testing.allocator.free(der);
        der = &.{};
    }
};

fn ignoreEvent(context: ?*anyopaque, event: *const platform.PlatformEvent) callconv(.c) void {
    _ = .{ context, event };
}

/// The answer that a new Browser gets from the TLS server at `port`, whose user has `entries` in the Keychain.
fn load(port: u16, entries: []const Entry) !curl.CURLcode {
    const browser_platform = try platform.createBrowserPlatform(testing.allocator, &.{}, .{ .context = null, .post = ignoreEvent });
    defer platform.destroyBrowserPlatform(browser_platform);
    try platform.adapter.setTrustStore(browser_platform, entries);
    var network = fetch.network.NetworkContext.init(testing.allocator);
    defer network.deinit();
    try network.configure(.{ .platform = browser_platform });
    return (try tls12.get(port, network.certOptions().trust.?, null)).code;
}

fn server() !*tls12.Server {
    return tls12.Server.start(testing.allocator, .{ .chain_pem_paths = &.{leaf_pem}, .key_pem_path = leaf_key, .scheme = .rsa_pkcs1_sha256 });
}

test "the system's own roots are read once for the process, however many Browsers connect" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    var system: System = .{};
    try system.install();
    defer system.remove();
    const site = try server();
    defer site.deinit();
    const unrelated = try tls12.derOf(testing.allocator, unrelated_pem);
    defer testing.allocator.free(unrelated);
    for (0..4) |_| try testing.expectEqual(@as(curl.CURLcode, curl.CURLE_OK), try load(site.port, &.{.{ .der = unrelated }}));
    try testing.expectEqual(@as(u32, 1), System.reads.load(.acquire));
}

test "what a user denies or an administrator adds is read for every Browser, beside the system's roots that are kept" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    var system: System = .{};
    try system.install();
    defer system.remove();
    const site = try server();
    defer site.deinit();
    const root = try tls12.derOf(testing.allocator, root_pem);
    defer testing.allocator.free(root);
    const unrelated = try tls12.derOf(testing.allocator, unrelated_pem);
    defer testing.allocator.free(unrelated);
    try testing.expectEqual(@as(curl.CURLcode, curl.CURLE_OK), try load(site.port, &.{.{ .der = unrelated }}));
    // "Never Trust", said between two Browsers' starts, by the user and by the administrator.
    const deny: []const platform.adapter.TrustSetting = &.{.{ .result = .deny }};
    try testing.expectEqual(@as(curl.CURLcode, curl.CURLE_PEER_FAILED_VERIFICATION), try load(site.port, &.{.{ .der = root, .settings = deny }}));
    try testing.expectEqual(@as(curl.CURLcode, curl.CURLE_PEER_FAILED_VERIFICATION), try load(site.port, &.{.{ .der = root, .domain = .admin, .settings = deny }}));
    // The user's word before the administrator's.
    try testing.expectEqual(@as(curl.CURLcode, curl.CURLE_OK), try load(site.port, &.{ .{ .der = root, .domain = .admin, .settings = deny }, .{ .der = root } }));
}

test "a transfer to an https server has them read by another thread while its connection is made; one to an http server does not" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    var system: System = .{};
    try system.install();
    defer system.remove();
    const backend = try fetch.network.LibcurlBackend.init(testing.allocator);
    defer backend.deinit();
    // Nobody listens on port 1: no connection, so no handshake that asks for them.
    try ask(backend, "http://127.0.0.1:1/");
    fetch.network.trust_ahead.settle();
    try testing.expectEqual(@as(u32, 0), System.reads.load(.acquire));
    try ask(backend, "https://127.0.0.1:1/");
    try ask(backend, "https://127.0.0.1:1/again");
    fetch.network.trust_ahead.settle();
    try testing.expectEqual(@as(u32, 1), System.reads.load(.acquire));
    try testing.expect(System.read_by.load(.acquire) != platform.currentThreadToken());
    // And the handshake that comes after finds them read.
    const site = try server();
    defer site.deinit();
    const unrelated = try tls12.derOf(testing.allocator, unrelated_pem);
    defer testing.allocator.free(unrelated);
    try testing.expectEqual(@as(curl.CURLcode, curl.CURLE_OK), try load(site.port, &.{.{ .der = unrelated }}));
    try testing.expectEqual(@as(u32, 1), System.reads.load(.acquire));
}

fn ask(backend: *fetch.network.LibcurlBackend, url: []const u8) !void {
    const request: fetch.network.NetworkRequest = .{ .url = url, .method = "GET", .headers = &.{}, .body = null, .timeout_ms = 10_000 };
    var answer = backend.getBackend().send(testing.allocator, &request, &.{}) catch return;
    answer.deinit();
    return error.SomebodyAnswered;
}

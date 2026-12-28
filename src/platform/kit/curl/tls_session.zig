//! What a connection's TLS handshake chose, asked of the TLS library itself:
//! curl hands out its session (CURLINFO_TLS_SSL_PTR), a type per backend -
//! the bundled libcurl's is BoringSSL's SSL (curl's OpenSSL backend,
//! lib/vtls/openssl.c ossl_get_internals; queue 276). fetch's curl_backend
//! and the WebSocket transport ask here, so neither knows the library.

const std = @import("std");
const trust = @import("trust.zig");
const c = trust.boringssl;

/// Declared with the types translate-c gives curl.h's (CURL is void, the
/// info and the result C enums), so it is the same extern as `fetch`'s
/// translation of it.
extern fn curl_easy_getinfo(curl: ?*anyopaque, info: c_uint, ...) c_uint;

/// curl.h's CURLINFO_TLS_SSL_PTR: CURLINFO_PTR (0x400000) + 45
/// (tests/fetch/boringssl1_tls_session_test.zig checks it against curl.h).
pub const CURLINFO_TLS_SSL_PTR: c_uint = 0x400000 + 45;
/// curl.h's CURLSSLBACKEND_OPENSSL, which a BoringSSL build reports
/// (CURLSSLBACKEND_BORINGSSL is an alias of it).
pub const CURLSSLBACKEND_OPENSSL: c_int = 1;

/// curl.h's struct curl_tlssessioninfo.
const TlsSessionInfo = extern struct {
    backend: c_int,
    internals: ?*anyopaque,
};

/// The protocol ALPN chose in the TLS handshake of `easy`'s connection
/// (SSL_get0_alpn_selected), or null: no TLS, no ALPN, another library.
/// Read while the transfer holds its connection (curl's
/// CURLOPT_PREREQFUNCTION, or after it). BORROWED from the session.
pub fn negotiatedAlpn(easy: *anyopaque) ?[]const u8 {
    if (comptime !trust.enabled) return null;
    var info: ?*const TlsSessionInfo = null;
    if (curl_easy_getinfo(easy, CURLINFO_TLS_SSL_PTR, &info) != 0) return null;
    const session = info orelse return null;
    if (session.backend != CURLSSLBACKEND_OPENSSL) return null;
    const ssl: *const c.SSL = @ptrCast(session.internals orelse return null);
    var protocol: [*c]const u8 = null;
    var len: c_uint = 0;
    c.SSL_get0_alpn_selected(ssl, &protocol, &len);
    if (protocol == null or len == 0) return null;
    return protocol[0..len];
}

/// Whether ALPN chose HTTP/2 ("h2") for `easy`'s connection: curl reports
/// the version only once a response arrives (CURLINFO_HTTP_VERSION), and a
/// CONNECT_ONLY connection gets no HTTP/2 layer of curl's at all.
pub fn negotiatedHttp2(easy: *anyopaque) bool {
    const protocol = negotiatedAlpn(easy) orelse return false;
    return std.mem.eql(u8, protocol, "h2");
}

// ============================================================================
// Who is at the other end, for a DevTools client (GitHub #1302)
// ============================================================================

/// What the handshake of a connection chose, and what the server's certificate says of
/// it. Every slice is OWNED.
pub const Peer = struct {
    /// "TLS 1.3".
    protocol: []const u8 = &.{},
    /// "ECDHE_RSA"; empty for TLS 1.3, whose cipher suites do not name it.
    key_exchange: []const u8 = &.{},
    /// "X25519MLKEM768"; empty: none.
    group: []const u8 = &.{},
    /// "AES_256_GCM".
    cipher: []const u8 = &.{},
    /// "HMAC-SHA1"; empty where the cipher itself vouches for the message.
    mac: []const u8 = &.{},
    /// The names of its owner and of who issued it: the common name, or the organization's
    /// or its unit's where there is none.
    subject: []const u8 = &.{},
    issuer: []const u8 = &.{},
    /// The host names and IP addresses that it is for (subjectAltName), in its order.
    names: []const []const u8 = &.{},
    /// Seconds since 1970.
    valid_from: i64 = 0,
    valid_to: i64 = 0,
    /// TLS's number of the signature that the server proved itself with; 0: none (a session
    /// that was resumed).
    signature_algorithm: u16 = 0,
    /// The server's name was not to be read on the way (Encrypted Client Hello).
    encrypted_hello: bool = false,

    pub fn deinit(self: *Peer, allocator: std.mem.Allocator) void {
        inline for (text_fields) |name| allocator.free(@field(self, name));
        for (self.names) |name| allocator.free(name);
        allocator.free(self.names);
        self.* = .{};
    }

    pub fn clone(self: *const Peer, allocator: std.mem.Allocator) std.mem.Allocator.Error!Peer {
        var copy: Peer = .{ .valid_from = self.valid_from, .valid_to = self.valid_to, .signature_algorithm = self.signature_algorithm, .encrypted_hello = self.encrypted_hello };
        errdefer copy.deinit(allocator);
        inline for (text_fields) |name| @field(copy, name) = try allocator.dupe(u8, @field(self, name));
        var names: Names = .{ .allocator = allocator };
        errdefer names.deinit();
        for (self.names) |name| try names.add(name);
        copy.names = try names.list.toOwnedSlice(allocator);
        return copy;
    }

    const text_fields = .{ "protocol", "key_exchange", "group", "cipher", "mac", "subject", "issuer" };

    const Names = struct {
        allocator: std.mem.Allocator,
        list: std.ArrayListUnmanaged([]const u8) = .empty,

        fn add(self: *Names, name: []const u8) std.mem.Allocator.Error!void {
            const copy = try self.allocator.dupe(u8, name);
            errdefer self.allocator.free(copy);
            try self.list.append(self.allocator, copy);
        }

        fn deinit(self: *Names) void {
            for (self.list.items) |name| self.allocator.free(name);
            self.list.deinit(self.allocator);
        }
    };
};

/// Who is at the other end of `easy`'s connection, or null: no TLS, another library, no
/// certificate that it can read. Read while the transfer holds its connection.
pub fn peerOf(easy: *anyopaque, allocator: std.mem.Allocator) std.mem.Allocator.Error!?Peer {
    if (comptime !trust.enabled) return null;
    var info: ?*const TlsSessionInfo = null;
    if (curl_easy_getinfo(easy, CURLINFO_TLS_SSL_PTR, &info) != 0) return null;
    const session = info orelse return null;
    if (session.backend != CURLSSLBACKEND_OPENSSL) return null;
    const ssl: *const c.SSL = @ptrCast(session.internals orelse return null);
    const leaf = c.SSL_get_peer_certificate(ssl) orelse return null;
    defer c.X509_free(leaf);
    defer c.ERR_clear_error();

    var peer: Peer = .{ .signature_algorithm = c.SSL_get_peer_signature_algorithm(ssl), .encrypted_hello = c.SSL_ech_accepted(ssl) != 0 };
    errdefer peer.deinit(allocator);
    peer.protocol = try allocator.dupe(u8, switch (c.SSL_version(ssl)) {
        0x0304 => "TLS 1.3",
        0x0303 => "TLS 1.2",
        0x0302 => "TLS 1.1",
        0x0301 => "TLS 1.0",
        else => "",
    });
    if (c.SSL_get_current_cipher(ssl)) |cipher| {
        const suite: Suite = .of(spanned(c.SSL_CIPHER_standard_name(cipher)));
        peer.key_exchange = try allocator.dupe(u8, suite.key_exchange);
        peer.cipher = try allocator.dupe(u8, suite.cipher);
        peer.mac = try allocator.dupe(u8, suite.mac);
    }
    const group = c.SSL_get_group_id(ssl);
    if (group != 0) peer.group = try allocator.dupe(u8, spanned(c.SSL_get_group_name(group)));
    peer.subject = try displayName(allocator, c.X509_get_subject_name(leaf));
    peer.issuer = try displayName(allocator, c.X509_get_issuer_name(leaf));
    _ = c.ASN1_TIME_to_posix(c.X509_get0_notBefore(leaf), &peer.valid_from);
    _ = c.ASN1_TIME_to_posix(c.X509_get0_notAfter(leaf), &peer.valid_to);
    peer.names = try alternativeNames(allocator, leaf);
    return peer;
}

fn spanned(text: [*c]const u8) []const u8 {
    return if (text != null) std.mem.span(text) else "";
}

/// A cipher suite's IETF name in its parts, as Chromium's net::SSLCipherSuiteToStrings has
/// them.
pub const Suite = struct {
    key_exchange: []const u8 = "",
    cipher: []const u8 = "",
    mac: []const u8 = "",

    pub fn of(name: []const u8) Suite {
        var rest = if (std.mem.startsWith(u8, name, "TLS_")) name[4..] else name;
        var suite: Suite = .{};
        if (std.mem.indexOf(u8, rest, "_WITH_")) |at| {
            suite.key_exchange = rest[0..at];
            rest = rest[at + "_WITH_".len ..];
        }
        const at = std.mem.lastIndexOfScalar(u8, rest, '_') orelse return suite;
        suite.cipher = rest[0..at];
        // With an AEAD the hash is the key schedule's.
        if (std.mem.endsWith(u8, suite.cipher, "_CBC")) suite.mac = if (std.mem.eql(u8, rest[at..], "_SHA256")) "HMAC-SHA256" else if (std.mem.eql(u8, rest[at..], "_SHA384")) "HMAC-SHA384" else "HMAC-SHA1";
        return suite;
    }
};

/// OWNED.
fn displayName(allocator: std.mem.Allocator, name: ?*const c.X509_NAME) std.mem.Allocator.Error![]const u8 {
    for ([_]c_int{ c.NID_commonName, c.NID_organizationName, c.NID_organizationalUnitName }) |nid| {
        const at = c.X509_NAME_get_index_by_NID(name, nid, -1);
        if (at < 0) continue;
        const text = c.X509_NAME_ENTRY_get_data(c.X509_NAME_get_entry(name, at));
        var utf8: [*c]u8 = null;
        const len = c.ASN1_STRING_to_UTF8(&utf8, text);
        if (len < 0) continue;
        defer c.OPENSSL_free(utf8);
        return allocator.dupe(u8, utf8[0..@intCast(len)]);
    }
    return allocator.dupe(u8, "");
}

/// OWNED.
fn alternativeNames(allocator: std.mem.Allocator, leaf: *const c.X509) std.mem.Allocator.Error![]const []const u8 {
    var names: Peer.Names = .{ .allocator = allocator };
    errdefer names.deinit();
    const list: ?*c.GENERAL_NAMES = @ptrCast(@alignCast(c.X509_get_ext_d2i(leaf, c.NID_subject_alt_name, null, null)));
    defer c.GENERAL_NAMES_free(list);
    for (0..c.OPENSSL_sk_num(@ptrCast(list))) |i| {
        var kind: c_int = 0;
        const value: *const c.ASN1_STRING = @ptrCast(@alignCast(c.GENERAL_NAME_get0_value(@ptrCast(@alignCast(c.OPENSSL_sk_value(@ptrCast(list), i))), &kind) orelse continue));
        if (kind != c.GEN_DNS and kind != c.GEN_IPADD) continue;
        const data = c.ASN1_STRING_get0_data(value);
        if (data == null) continue;
        const bytes = data[0..@intCast(c.ASN1_STRING_length(value))];
        if (kind == c.GEN_DNS) {
            try names.add(bytes);
            continue;
        }
        var buffer: [64]u8 = undefined;
        var out: std.Io.Writer = .fixed(&buffer);
        switch (bytes.len) {
            4 => out.print("{d}.{d}.{d}.{d}", .{ bytes[0], bytes[1], bytes[2], bytes[3] }) catch continue,
            16 => (std.Io.net.Ip6Address.Unresolved{ .bytes = bytes[0..16].*, .interface_name = null }).format(&out) catch continue,
            else => continue,
        }
        try names.add(out.buffered());
    }
    return names.list.toOwnedSlice(allocator);
}

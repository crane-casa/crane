//! macOS's TLS trust store (protocol systemTrustAnchors; GitHub #132): the
//! certificates of the user, admin and system trust settings domains,
//! through Security.framework, each judged by its trust settings for TLS
//! server authentication with the kit's rules (kit/curl/system_trust.zig).
//!
//! What a Keychain holds is trusted only through trust settings, as in
//! Chrome and Firefox: Chrome's TrustStoreMac reads the user and admin
//! domains beside its own root store (net/cert/internal/trust_store_mac.cc,
//! TrustDomainCacheFullCerts::Initialize, IsCertificateTrustedForPolicy;
//! Chromium 9521cd97d3f3), Firefox's enterprise roots do the same
//! (security/manager/ssl/EnterpriseRoots.cpp GatherEnterpriseCertsMacOS;
//! security.enterprise_roots.enabled, true by default). So a root a TLS
//! inspecting agent, antivirus or a developer proxy installs and trusts
//! (Keychain Access "Always Trust", `security add-trusted-cert`) is an
//! anchor, and one marked "Never Trust" is denied - even a public root.
//! Crane has no root store of its own: its public roots are the system
//! domain's, the roots macOS ships and Safari trusts (157 on macOS 27, where
//! the static /etc/ssl/cert.pem holds 128 and misses GlobalSign Root E46,
//! which a production host chains to). Apple's precedence: user settings
//! override admin settings, which override the system's (SecTrustSettings.h;
//! Firefox's GetCertificateTrustResult).
//!
//! Each certificate is evaluated once, with the settings of every domain
//! that lists it (SecTrustSettingsCopyCertificates) - a certificate's
//! settings are asked only of a domain that has some, as Chrome's
//! per-domain caches do. The system's domain is read once for the process, by
//! a thread of its own where a program asks for it ahead
//! (system_trust.SystemRoots): Chrome and Firefox, whose public roots are
//! built in, never read it; what they read, the user's and the
//! administrator's domains, Chrome has a worker thread read when it starts
//! (net/cert/internal/system_trust_store.cc, InitializeTrustStoreMacCache)
//! and Firefox a background task (security/manager/ssl/nsNSSComponent.cpp,
//! BackgroundImportEnterpriseCertsTask); Safari has trustd judge its
//! certificates, a process that macOS starts with itself. Security.framework's SecTrust*, SecPolicy* and
//! SecKeychain* calls must not run concurrently (Chromium's
//! crypto/apple/security_framework_lock.h, which serializes them behind one
//! process lock): `security_framework_lock` does that here (ruling tls1-4).
//!
//! The decision 6 of the platform protocol (2026-10-09) named SecTrust in
//! the TLS library's verify callback; macOS takes these anchors instead (for
//! Chrome's own verifier, kit/curl trust.zig, since queue 276), as Chrome
//! and Firefox do (ruling tls1-5): SecTrustEvaluate can block on AIA and
//! OCSP fetches inside curl's network thread. Decision 6 stays open for
//! iOS, which has no trust settings API.

const std = @import("std");
const platform = @import("platform");
const system_trust = @import("kit_curl").system_trust;

const log = std.log.scoped(.trust_store);

const CFTypeRef = *const anyopaque;
const CFIndex = isize;
const OSStatus = i32;

extern "c" fn CFRelease(cf: CFTypeRef) void;
extern "c" fn CFEqual(a: CFTypeRef, b: CFTypeRef) u8;
extern "c" fn CFGetTypeID(cf: CFTypeRef) usize;
extern "c" fn CFNumberGetTypeID() usize;
extern "c" fn CFNumberGetValue(number: CFTypeRef, the_type: CFIndex, value: *anyopaque) u8;
extern "c" fn CFArrayGetCount(array: CFTypeRef) CFIndex;
// The same declarations fonts.zig makes, type for type: one symbol, one type.
extern "c" fn CFArrayGetValueAtIndex(array: CFTypeRef, index: CFIndex) CFTypeRef;
extern "c" fn CFDataGetBytePtr(data: CFTypeRef) [*]const u8;
extern "c" fn CFDataGetLength(data: CFTypeRef) CFIndex;
extern "c" fn CFDictionaryContainsKey(dictionary: CFTypeRef, key: CFTypeRef) u8;
extern "c" fn CFDictionaryGetValue(dictionary: CFTypeRef, key: CFTypeRef) ?CFTypeRef;
extern "c" fn CFStringCreateWithCString(allocator: ?CFTypeRef, string: [*:0]const u8, encoding: u32) ?CFTypeRef;

extern "c" fn SecTrustSettingsCopyCertificates(domain: u32, certificates: *?CFTypeRef) OSStatus;
extern "c" fn SecTrustSettingsCopyTrustSettings(certificate: CFTypeRef, domain: u32, settings: *?CFTypeRef) OSStatus;
extern "c" fn SecCertificateCopyData(certificate: CFTypeRef) ?CFTypeRef;
extern "c" fn SecCertificateCopyNormalizedSubjectSequence(certificate: CFTypeRef) ?CFTypeRef;
extern "c" fn SecCertificateCopyNormalizedIssuerSequence(certificate: CFTypeRef) ?CFTypeRef;
extern "c" fn SecPolicyGetTypeID() usize;
extern "c" fn SecPolicyCopyProperties(policy: CFTypeRef) ?CFTypeRef;
extern "c" const kSecPolicyOid: CFTypeRef;
extern "c" const kSecPolicyAppleSSL: CFTypeRef;

/// CFNumberType kCFNumberSInt32Type, CFStringEncoding kCFStringEncodingUTF8.
const kCFNumberSInt32Type: CFIndex = 3;
const kCFStringEncodingUTF8: u32 = 0x08000100;
/// SecBase.h.
const errSecItemNotFound: OSStatus = -25300;
const errSecNoTrustSettings: OSStatus = -25263;

// process-wide: Security.framework's SecTrust*/SecPolicy*/SecKeychain* calls must not run concurrently (Chromium crypto/apple/security_framework_lock.h serializes them behind one process lock), and two Browsers' first HTTPS connections may walk the trust settings at once on their own network threads; a lock, ruling tls1-4
var security_framework_lock: std.Io.Mutex = .init;

/// The trust settings dictionary keys (SecTrustSettings.h): CFSTR() macros,
/// not exported symbols, so made here; a dictionary finds a key by value.
const Keys = struct {
    application: CFTypeRef,
    policy: CFTypeRef,
    policy_string: CFTypeRef,
    key_usage: CFTypeRef,
    result: CFTypeRef,

    fn make() ?Keys {
        var keys: Keys = undefined;
        var made: usize = 0;
        inline for (.{ .{ "application", "kSecTrustSettingsApplication" }, .{ "policy", "kSecTrustSettingsPolicy" }, .{ "policy_string", "kSecTrustSettingsPolicyString" }, .{ "key_usage", "kSecTrustSettingsKeyUsage" }, .{ "result", "kSecTrustSettingsResult" } }) |entry| {
            if (CFStringCreateWithCString(null, entry[1], kCFStringEncodingUTF8)) |string| {
                @field(keys, entry[0]) = string;
                made += 1;
            } else {
                keys.releaseFirst(made);
                return null;
            }
        }
        return keys;
    }

    fn releaseFirst(self: *const Keys, count: usize) void {
        inline for (.{ "application", "policy", "policy_string", "key_usage", "result" }, 0..) |name, i| {
            if (i < count) CFRelease(@field(self, name));
        }
    }

    fn release(self: *const Keys) void {
        self.releaseFirst(5);
    }
};

/// The system's own domain, which is all but a few milliseconds of the walk.
// process-wide: the roots that come with macOS are one list for all Browsers, and none of them can change it; read once (system_trust.SystemRoots)
var system_roots: system_trust.SystemRoots = .{ .read = readSystemRoots };

/// systemTrustAnchors on macOS.
pub fn systemTrustAnchors(allocator: std.mem.Allocator, browser: ?*platform.BrowserPlatform, sink: platform.TrustAnchorSink) void {
    _ = browser;
    const system = system_roots.get();
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Read for every Browser: Keychain Access and `security` change them while this runs.
    const user = readDomain(arena, .user) catch |err| return unread(err);
    const admin = readDomain(arena, .admin) catch |err| return unread(err);
    system_trust.anchorsOfDomains(.{ user, admin, system }, sink);
}

/// readTrustAnchorsAhead on macOS.
pub fn readTrustAnchorsAhead() ?platform.Thread {
    return system_roots.readAhead();
}

fn unread(err: anyerror) void {
    log.warn("the macOS trust settings could not be read: {s}", .{@errorName(err)});
}

fn readSystemRoots(arena: std.mem.Allocator) error{OutOfMemory}![]const system_trust.Listed {
    return readDomain(arena, .system);
}

/// The certificates that `domain` lists, with their settings there.
fn readDomain(arena: std.mem.Allocator, domain: system_trust.Domain) error{OutOfMemory}![]const system_trust.Listed {
    std.Io.Threaded.mutexLockUncancelable(&security_framework_lock);
    defer std.Io.Threaded.mutexUnlock(&security_framework_lock);
    const keys = Keys.make() orelse return error.OutOfMemory;
    defer keys.release();

    var maybe_list: ?CFTypeRef = null;
    const status = SecTrustSettingsCopyCertificates(@backingInt(domain), &maybe_list);
    if (status != 0) {
        // No settings in that domain - the usual answer for user and admin.
        if (status != errSecNoTrustSettings) log.warn("SecTrustSettingsCopyCertificates({s}): OSStatus {d}", .{ @tagName(domain), status });
        return &.{};
    }
    const list = maybe_list.?;
    defer CFRelease(list);
    const count = CFArrayGetCount(list);
    var certificates: std.ArrayList(system_trust.Listed) = try .initCapacity(arena, @intCast(@max(count, 0)));
    var at: CFIndex = 0;
    while (at < count) : (at += 1) {
        const certificate = CFArrayGetValueAtIndex(list, at);
        const data = copyData(certificate) orelse continue;
        defer CFRelease(data.data);
        const der = try arena.dupe(u8, data.bytes);
        certificates.appendAssumeCapacity(.{ .der = der, .self_issued = selfIssued(certificate, der), .settings = try settingsIn(arena, &keys, certificate, domain) });
    }
    return certificates.items;
}

const Data = struct { data: CFTypeRef, bytes: []const u8 };

fn copyData(certificate: CFTypeRef) ?Data {
    const data = SecCertificateCopyData(certificate) orelse return null;
    const len = CFDataGetLength(data);
    if (len <= 0) {
        CFRelease(data);
        return null;
    }
    return .{ .data = data, .bytes = CFDataGetBytePtr(data)[0..@intCast(len)] };
}

/// Whether the certificate's normalized subject is its normalized issuer
/// (Chrome: `normalized_subject() == normalized_issuer()`), by
/// Security.framework's normalized sequences; the raw names when it has none.
fn selfIssued(certificate: CFTypeRef, der: []const u8) bool {
    const subject = SecCertificateCopyNormalizedSubjectSequence(certificate);
    defer if (subject) |s| CFRelease(s);
    const issuer = SecCertificateCopyNormalizedIssuerSequence(certificate);
    defer if (issuer) |s| CFRelease(s);
    if (subject != null and issuer != null) return CFEqual(subject.?, issuer.?) != 0;
    return system_trust.selfIssued(der) orelse false;
}

/// The certificate's trust settings in `domain`, as the kit's rules read
/// them; null when it has none there.
fn settingsIn(arena: std.mem.Allocator, keys: *const Keys, certificate: CFTypeRef, domain: system_trust.Domain) error{OutOfMemory}!?[]const system_trust.TrustSetting {
    var array: ?CFTypeRef = null;
    const status = SecTrustSettingsCopyTrustSettings(certificate, @backingInt(domain), &array);
    if (status != 0) {
        if (status != errSecItemNotFound) log.warn("SecTrustSettingsCopyTrustSettings({s}): OSStatus {d}", .{ @tagName(domain), status });
        return null;
    }
    defer CFRelease(array.?);
    const count: usize = @intCast(@max(CFArrayGetCount(array.?), 0));
    const settings = try arena.alloc(system_trust.TrustSetting, count);
    for (settings, 0..) |*setting, i| {
        setting.* = .{};
        const dictionary = CFArrayGetValueAtIndex(array.?, @intCast(i));
        setting.application = CFDictionaryContainsKey(dictionary, keys.application) != 0;
        setting.policy_string = CFDictionaryContainsKey(dictionary, keys.policy_string) != 0;
        if (CFDictionaryContainsKey(dictionary, keys.policy) != 0) setting.ssl_policy = isSslPolicy(CFDictionaryGetValue(dictionary, keys.policy));
        if (CFDictionaryContainsKey(dictionary, keys.key_usage) != 0) setting.key_usage = if (int32(CFDictionaryGetValue(dictionary, keys.key_usage))) |usage| @as(u32, @bitCast(usage)) else 0;
        if (CFDictionaryContainsKey(dictionary, keys.result) != 0) setting.result = if (int32(CFDictionaryGetValue(dictionary, keys.result))) |result| system_trust.Result.of(result) else .invalid;
    }
    return settings;
}

/// Whether `value` is a SecPolicy whose OID is TLS server authentication's
/// (kSecPolicyAppleSSL).
fn isSslPolicy(value: ?CFTypeRef) bool {
    const policy = value orelse return false;
    if (CFGetTypeID(policy) != SecPolicyGetTypeID()) return false;
    const properties = SecPolicyCopyProperties(policy) orelse return false;
    defer CFRelease(properties);
    const oid = CFDictionaryGetValue(properties, kSecPolicyOid) orelse return false;
    return CFEqual(oid, kSecPolicyAppleSSL) != 0;
}

/// `value` as an SInt32 CFNumber; null when it is none.
fn int32(value: ?CFTypeRef) ?i32 {
    const number = value orelse return null;
    if (CFGetTypeID(number) != CFNumberGetTypeID()) return null;
    var out: i32 = 0;
    if (CFNumberGetValue(number, kCFNumberSInt32Type, &out) == 0) return null;
    return out;
}

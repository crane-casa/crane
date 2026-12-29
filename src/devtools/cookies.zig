//! The DevTools protocol's cookies (GH #229): the cookie a client's
//! Network.CookieParam describes, and the reads and writes the Network and
//! Storage cookie commands make on a browser context's jar - each through the
//! jar's own algorithms, as Chrome's commands go through its CookieMonster:
//! layered cookies "Store a Cookie" (cookiestore.storeCookie) and "Retrieve
//! Cookies" (CookieJar.retrieve), under the jar's lock, so a cookie a client
//! sets is the cookie a page's document.cookie and requests then see, and
//! every change is told to the jar's hearers (cookieStore change events).
//!
//! Chrome's answers: Chrome for Testing 157.0.8103.78 over raw CDP (lane
//! cookie1, tmp/probes/cookie1/probe1.mjs and result-probe1-chrome-1.txt),
//! and Chromium's code at 157.0.8103.78 (BSD-3-Clause), which this follows
//! function by function (THIRD_PARTY_NOTICES.md):
//! - content/browser/devtools/protocol/network_handler.cc: BuildCookie,
//!   MakeCookieFromProtocolValues, ComputeCookieURLs,
//!   CookieRetrieverNetworkService, FilterCookies, NetworkHandler::SetCookie
//!   / SetCookies / DeleteCookies / ClearBrowserCookies / GetCookies /
//!   GetAllCookies;
//! - net/cookies/cookie_util.cc IsCookiePrefixValid / HasHiddenPrefixName /
//!   IsCookiePartitionedValid / GetCookieDomainWithString,
//!   net/cookies/cookie_partition_key.cc FromUntrustedInput /
//!   FromNetworkIsolationKey.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cookiestore = @import("cookiestore");
const url = @import("url");
const protocol = @import("protocol/root.zig");
const StorageKey = @import("dom").storage_events.StorageKey;

const N = protocol.Network;
const Cookie = cookiestore.Cookie;
const CookieJar = cookiestore.CookieJar;
const ParsedCookie = cookiestore.http_integration.ParsedCookie;

/// A Network.CookieParam as Chrome reads one: its string enums stay strings,
/// for Chrome takes a sameSite or priority it does not know as the default
/// (the probe: "Bogus" and "lax" set a cookie with no SameSite, "Bogus" one
/// of priority Medium) and refuses only an unknown sourceScheme, with its
/// own message. Unknown fields are ignored (Puppeteer sends whole Cookie
/// objects back).
pub const Param = struct {
    name: []const u8,
    value: []const u8,
    url: ?[]const u8 = null,
    domain: ?[]const u8 = null,
    path: ?[]const u8 = null,
    secure: ?bool = null,
    httpOnly: ?bool = null,
    sameSite: ?[]const u8 = null,
    /// A number (`decoded` checks: std.json would read a string as one).
    expires: ?std.json.Value = null,
    priority: ?[]const u8 = null,
    sourceScheme: ?[]const u8 = null,
    /// An integer (`decoded` checks).
    sourcePort: ?std.json.Value = null,
    partitionKey: ?N.CookiePartitionKey = null,

    /// Whether the numbers are numbers, as crdtp's decoding of the params
    /// requires (the probe: "expires":"123" is -32602 "Invalid
    /// parameters"); a JSON null reads as absent.
    pub fn decoded(self: Param) bool {
        if (self.expires) |v| switch (v) {
            .integer, .float, .null => {},
            else => return false,
        };
        if (self.sourcePort) |v| switch (v) {
            .integer, .null => {},
            .float => |f| if (@round(f) != f) return false,
            else => return false,
        };
        return true;
    }

    fn expiresSeconds(self: Param) ?f64 {
        const v = self.expires orelse return null;
        return switch (v) {
            .integer => |i| @floatFromInt(i),
            .float => |f| f,
            else => null,
        };
    }

    fn port(self: Param) ?i64 {
        const v = self.sourcePort orelse return null;
        return switch (v) {
            .integer => |i| i,
            .float => |f| std.math.lossyCast(i64, f),
            else => null,
        };
    }
};

/// Why MakeCookieFromProtocolValues refuses a cookie: each -32602 with
/// Chrome's message.
pub const Refusal = enum {
    no_url_or_domain,
    url_not_http,
    partition_key,
    sanitize,
    source_scheme,
    insecure_source_scheme,
    source_port,
    source_port_mismatch,

    pub fn message(self: Refusal) []const u8 {
        return switch (self) {
            .no_url_or_domain => "At least one of the url or domain needs to be specified",
            .url_not_http => "URL must have scheme http or https",
            .partition_key => "Deserializing cookie partition key failed",
            .sanitize => "Sanitizing cookie failed",
            .source_scheme => "Invalid cookie source scheme",
            .insecure_source_scheme => "Secure attribute cannot be set for a cookie with an insecure source scheme",
            .source_port => "Invalid source port",
            .source_port_mismatch => "Source port does not match the url's specified port",
        };
    }
};

/// The cookie a Param describes, and the host "Store a Cookie" takes it
/// from.
pub const Made = struct {
    parsed: ParsedCookie,
    host: []const u8,
};

pub const Outcome = union(enum) {
    made: Made,
    refused: Refusal,
};

/// RFC 6265bis's limits, which Chrome's checks use
/// (kMaxCookieNamePlusValueSize, kMaxCookieAttributeValueSize).
const max_name_value_size = cookiestore.http_integration.max_name_value_size;
const max_attribute_value_size = cookiestore.http_integration.max_attribute_value_size;
/// The cookie age limit (CanonicalCookie::ValidateAndAdjustExpiryDate).
const age_limit_ms = cookiestore.http_integration.cookie_age_limit_ms;

/// Chrome's MakeCookieFromProtocolValues, and what a cookie needs to be one
/// (`checked`): the cookie `param` describes, or why it is refused. Everything in
/// `arena`.
pub fn make(arena: Allocator, param: Param, now_ms: i64) !Outcome {
    const url_spec = param.url orelse "";
    var normalized_domain: []const u8 = param.domain orelse "";
    // 1. A url or a domain.
    if (url_spec.len == 0 and normalized_domain.len == 0) return .{ .refused = .no_url_or_domain };
    // 2. The url: http or https; a secure scheme makes the cookie Secure;
    //    its host is the domain when none was given. Its path and port go
    //    no further (the probe: a cookie set with url http://a.test:P/x/y
    //    has path "/" and source port 80) - but an explicit port must equal
    //    a sourcePort given (step 12).
    var secure = param.secure orelse false;
    var url_port: ?u16 = null;
    if (url_spec.len != 0) {
        const source = (try parseUrl(arena, url_spec)) orelse return .{ .refused = .url_not_http };
        if (!std.mem.eql(u8, source.scheme, "http") and !std.mem.eql(u8, source.scheme, "https")) return .{ .refused = .url_not_http };
        secure = secure or std.mem.eql(u8, source.scheme, "https");
        url_port = source.port;
        if (normalized_domain.len == 0) normalized_domain = source.host;
    }
    // 3. A domain with a leading dot is the cookie's Domain attribute; one
    //    without is only the host of a host-only cookie.
    var url_host = normalized_domain;
    if (normalized_domain.len != 0) {
        if (normalized_domain[0] == '.') url_host = normalized_domain[1..] else normalized_domain = "";
    }
    // 4. The URL the cookie is made for: "http(s)://" and that host.
    // 5. The expiry: none below 0, the epoch at 0, else those seconds.
    var expiry_ms: ?i64 = null;
    if (param.expiresSeconds()) |expires| if (expires >= 0) {
        expiry_ms = if (expires == 0) 0 else secondsToMillis(expires);
    };
    // 6-7. SameSite and priority: exactly Chrome's names, else the default.
    const same_site: cookiestore.SameSite = blk: {
        const text = param.sameSite orelse break :blk .unset;
        if (std.mem.eql(u8, text, "Lax")) break :blk .lax;
        if (std.mem.eql(u8, text, "Strict")) break :blk .strict;
        if (std.mem.eql(u8, text, "None")) break :blk .none;
        break :blk .unset;
    };
    const priority: cookiestore.cookie.Priority = blk: {
        const text = param.priority orelse break :blk .medium;
        if (std.mem.eql(u8, text, "High")) break :blk .high;
        if (std.mem.eql(u8, text, "Low")) break :blk .low;
        break :blk .medium;
    };
    // 8. The partition key, from a non-empty topLevelSite: the site it names
    //    (CookiePartitionKey::FromUntrustedInput, loose: "https://a.test/x"
    //    and "https://sub.a.test" are https://a.test), or a refusal for one
    //    that is no site.
    var partition_key: ?cookiestore.PartitionKey = null;
    if (param.partitionKey) |key| if (key.topLevelSite.len != 0) {
        const site = (try topLevelSiteOf(arena, key.topLevelSite)) orelse return .{ .refused = .partition_key };
        partition_key = .{ .top_level_site = site, .has_cross_site_ancestor = key.hasCrossSiteAncestor, .allocator = null };
    };
    const http_only = param.httpOnly orelse false;

    // 9. What a cookie needs to be one (`checked`).
    const domain_attribute = normalized_domain.len != 0;
    const name = param.name;
    const value = param.value;
    const sound = (try checked(arena, .{
        .name = name,
        .value = value,
        .path = param.path orelse "",
        .domain = normalized_domain,
        .url_host = url_host,
        .secure = secure,
        .http_only = http_only,
        .partitioned = partition_key != null,
        .expiry_ms = expiry_ms,
        .now_ms = now_ms,
    })) orelse return .{ .refused = .sanitize };
    const host = sound.host;
    const cookie_path = sound.path;
    expiry_ms = sound.expiry_ms;

    // The source scheme and port: a Secure cookie's are Secure and 443, another's
    // NonSecure and 80 ...
    var source_scheme: cookiestore.cookie.SourceScheme = if (secure) .secure else .non_secure;
    var source_port: i32 = if (secure) 443 else 80;
    // 10-11. ... unless the client names its own.
    if (param.sourceScheme) |text| {
        source_scheme = if (std.mem.eql(u8, text, "Unset"))
            .unset
        else if (std.mem.eql(u8, text, "NonSecure"))
            .non_secure
        else if (std.mem.eql(u8, text, "Secure"))
            .secure
        else
            return .{ .refused = .source_scheme };
        if (secure and source_scheme == .non_secure) return .{ .refused = .insecure_source_scheme };
    }
    // 12. A port: -1 (unspecified) or 1-65535, and the url's own when it
    //     names one other than its scheme's default.
    if (param.port()) |port| {
        if (port != -1 and (port < 1 or port > 65535)) return .{ .refused = .source_port };
        if (url_port) |named| if (named != port) return .{ .refused = .source_port_mismatch };
        source_port = @intCast(port);
    }

    var parsed: ParsedCookie = .{ .cookie = try Cookie.init(arena, name, value) };
    const cookie = &parsed.cookie;
    cookie.secure = secure;
    cookie.http_only = http_only;
    cookie.same_site = same_site;
    cookie.priority = priority;
    cookie.expiry_time = expiry_ms;
    cookie.source_scheme = source_scheme;
    cookie.source_port = source_port;
    cookie.partition_key = partition_key;
    try cookie.setPath(cookie_path);
    cookie.has_path = true;
    if (domain_attribute) {
        // The Domain attribute, canonical (GetCookieDomainWithString's
        // CanonicalizeHost: lowercase, IDNA); "Store a Cookie" decides
        // whether it stays a Domain cookie (a public suffix that is the
        // host, steps 5-7; an IP address, as Chrome).
        try cookie.setDomain(host);
    } else {
        cookie.host_only = true;
    }
    return .{ .made = .{ .parsed = parsed, .host = host } };
}

/// A cookie that a client describes, as `make` has read it.
const Described = struct {
    name: []const u8,
    value: []const u8,
    /// Empty where none was given.
    path: []const u8,
    /// The Domain attribute, with its dot in front; empty for a host-only cookie.
    domain: []const u8,
    /// The host that the cookie is for.
    url_host: []const u8,
    secure: bool,
    http_only: bool,
    partitioned: bool,
    expiry_ms: ?i64,
    now_ms: i64,
};

const Sound = struct {
    /// The host, as the URL Standard serializes it.
    host: []const u8,
    path: []const u8,
    expiry_ms: ?i64,
};

/// What a client's cookie has to be to be one, or null for one that cannot be. Written from RFC 6265bis (draft 22), 5.5 to 5.7.
///
/// The standard reads a server's line, and a client gives the parts. So a cookie can be set if a line that says these parts would make this very
/// cookie: what the line's reader cuts off, takes for something else or ignores is refused, and the client is told, rather than that another
/// cookie is kept for it. Chrome 160's protocol and Firefox 162's driver answer so too. They part on a tab inside a name or a value: the standard and
/// Firefox take it, Chrome does not. Safari was not asked.
fn checked(arena: Allocator, cookie: Described) !?Sound {
    // The name and the value (5.6 steps 1 to 5, 5.7 steps 2 to 4). Without a name the value is sent alone: a "=" in it, or a prefix, would be read as
    // a name's (5.7 step 22).
    const nameless = cookie.name.len == 0;
    if (!staysWhole(cookie.name, ";=") or !staysWhole(cookie.value, if (nameless) ";=" else ";")) return null;
    if (nameless and (cookie.value.len == 0 or prefixOf(cookie.value) != .none)) return null;
    if (cookie.name.len + cookie.value.len > max_name_value_size) return null;

    // The path (5.6.4, 5.6 step 6). A URL's path has no tab, so no request would have such a cookie. Measured as it is kept.
    const said_path = if (cookie.path.len == 0) "/" else cookie.path;
    if (said_path[0] != '/' or !staysWhole(said_path, ";\t")) return null;
    const path = try canonicalPath(arena, said_path);
    if (path.len > max_attribute_value_size) return null;

    // The host. A Domain attribute (5.6.3) is one as it stands. What stands for a URL's is read as in a URL, where a port may follow.
    const host = if (cookie.domain.len != 0)
        try attributeHost(arena, cookie.domain, cookie.url_host)
    else if (try parseUrl(arena, try std.fmt.allocPrint(arena, "http://{s}", .{cookie.url_host}))) |parsed| parsed.host else null;
    if (host == null or host.?.len == 0) return null;

    // What a prefix promises, of the path as it was said (5.7 steps 20 and 21), and a partition's Secure (partitioned cookies, 2.3).
    if (!prefixValid(cookie.name, cookie.secure, cookie.http_only, cookie.domain.len != 0, said_path)) return null;
    if (cookie.partitioned and !cookie.secure) return null;

    return .{
        .host = host.?,
        .path = path,
        // No longer than the limit from now (5.5).
        .expiry_ms = if (cookie.expiry_ms) |at| @min(at, cookie.now_ms +| age_limit_ms) else null,
    };
}

/// Whether a line gives `text` back as it is: no control but a tab, which ends the reading of the whole line (5.6 step 1), none of `ends`, and no
/// white space at either end, which is taken off (5.6 step 4).
fn staysWhole(text: []const u8, ends: []const u8) bool {
    if (std.mem.trim(u8, text, " \t").len != text.len) return false;
    for (text) |c| if ((std.ascii.isControl(c) and c != '\t') or std.mem.indexOfScalar(u8, ends, c) != null) return false;
    return true;
}

/// The host that a Domain attribute names, `name` without its dot in front, or null for one that names none or is too long (5.6 step 6).
fn attributeHost(arena: Allocator, attribute: []const u8, name: []const u8) !?[]const u8 {
    if (attribute.len > max_attribute_value_size or name.len == 0 or name[0] == '.') return null;
    const host = url.host_parser.parseHost(arena, name, false, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    return try url.host_serializer.serializeHost(arena, host);
}

/// NetworkHandler::SetCookie's store: the cookie into `jar` through "Store
/// a Cookie", as CookieManager::SetCanonicalCookie takes it from a DevTools
/// client - from a simulated https source (cookie_util::
/// SimulatedCookieSource(cookie, "https")), HttpOnly included, every
/// SameSite context allowed (SameSiteCookieContext::MakeInclusive). Whether
/// it was stored (or left as it was): a refusal - SameSite=None without
/// Secure - is false.
pub fn store(arena: Allocator, jar: *CookieJar, made: *Made) !bool {
    jar.lock();
    defer jar.unlock();
    const result = try cookiestore.storeCookie(arena, jar, &made.parsed, .{
        .is_secure = true,
        .host = made.host,
        .http_only_allowed = true,
        .same_site_strict_or_lax_allowed = true,
    });
    return result != .ignored;
}

/// NetworkHandler::SetCookies (Network.setCookies, Storage.setCookies):
/// every cookie made first - one refused stores none, and the command
/// fails "Invalid cookie fields" - then each stored, one the store refuses
/// dropped without a word. False for a refusal. The caller has checked each
/// param is `decoded` (a failure there is the params', -32602 "Invalid
/// parameters", before anything else).
pub fn setAll(arena: Allocator, jar: *CookieJar, params: []const Param, now_ms: i64) !bool {
    const made = try arena.alloc(Made, params.len);
    for (params, made) |param, *slot| switch (try make(arena, param, now_ms)) {
        .made => |m| slot.* = m,
        .refused => return false,
    };
    for (made) |*m| _ = try store(arena, jar, m);
    return true;
}

/// Network.getCookies: the cookies for each of `urls` (Chrome's
/// CookieRetrieverNetworkService: CookieMonster::GetCookieList with
/// CookieOptions::MakeAllInclusive - HttpOnly and every SameSite cookie,
/// Secure ones only for a secure URL), without duplicates. A URL that does
/// not parse, or whose scheme keeps no cookies, has none. A partitioned
/// cookie is the page's only: its partition key is the top-level site of
/// `top_level_url` - the session's page - with a cross-site ancestor when
/// the URL is cross-site to it (CookiePartitionKey::FromNetworkIsolationKey);
/// a page with no site (about:blank) has no partition. Chrome's answer's
/// order is a hash map's, which no client reads; this one's is the URLs'
/// and, within each, retrieval's sort.
pub fn forUrls(arena: Allocator, jar: *CookieJar, urls: []const []const u8, top_level_url: ?[]const u8) ![]const N.Cookie {
    var out: std.ArrayList(N.Cookie) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    const top_site: ?[]const u8 = if (top_level_url) |top| blk: {
        const parsed = (try parseUrl(arena, top)) orelse break :blk null;
        break :blk try cookiestore.siteOf(arena, try parsed.serialized(arena));
    } else null;
    for (urls) |text| {
        const parsed = (try parseUrl(arena, text)) orelse continue;
        const serialized = try parsed.serialized(arena);
        // Retrieval's own reading of the URL: http(s) and ws(s) only.
        const request = cookiestore.RequestUrl.of(serialized) orelse continue;
        const partition: ?cookiestore.PartitionKey = if (top_site) |site| .{
            .top_level_site = site,
            .has_cross_site_ancestor = !try cookiestore.sameSite(arena, top_level_url.?, serialized),
        } else null;
        var cookies = blk: {
            jar.lock();
            defer jar.unlock();
            // A Secure cookie only for a URL deemed secure: https, wss, or
            // a potentially trustworthy http URL such as http://localhost,
            // as Chrome's IncludeForRequestURL (RequestUrl.secure).
            break :blk try jar.retrieve(.{
                .host = request.host,
                .path = request.path,
                .is_http = true,
                .is_secure = request.secure,
                .same_site = .strict_or_less,
                .partition_key = partition,
            });
        };
        defer {
            for (cookies.items) |*c| c.deinit();
            cookies.deinit(jar.allocator);
        }
        for (cookies.items) |*cookie| {
            // Chrome's key: name, domain, path, Secure, and partition.
            const key = try std.fmt.allocPrint(arena, "{s}\x00{s}\x00{}\x00{s}\x00{}\x00{s}\x00{}", .{
                cookie.name,
                cookie.domain orelse "",
                cookie.host_only,
                cookie.path,
                cookie.secure,
                if (cookie.partition_key) |k| k.top_level_site else "",
                if (cookie.partition_key) |k| k.has_cross_site_ancestor else false,
            });
            const entry = try seen.getOrPut(arena, key);
            if (entry.found_existing) continue;
            try out.append(arena, try toProtocol(arena, cookie));
        }
    }
    return out.items;
}

/// Network.getAllCookies and Storage.getCookies: every cookie of the jar,
/// in the order of Chrome's answer (longer paths first, then the one that was
/// made earlier), expired ones collected first, none touched.
pub fn all(arena: Allocator, jar: *CookieJar) ![]const N.Cookie {
    var cookies = blk: {
        jar.lock();
        defer jar.unlock();
        break :blk try jar.snapshot();
    };
    defer {
        for (cookies.items) |*c| c.deinit();
        cookies.deinit(jar.allocator);
    }
    const out = try arena.alloc(N.Cookie, cookies.items.len);
    for (cookies.items, out) |*cookie, *slot| slot.* = try toProtocol(arena, cookie);
    return out;
}

/// Network.deleteCookies' refusals (-32602).
pub const DeleteRefusal = enum {
    no_url_or_domain,
    url_not_http,

    pub fn message(self: DeleteRefusal) []const u8 {
        return switch (self) {
            .no_url_or_domain => "At least one of the url and domain needs to be specified",
            .url_not_http => "An http or https url URL must be specified",
        };
    }
};

/// NetworkHandler::DeleteCookies: every cookie whose name is `name`, whose
/// domain - as Chrome writes it, with a leading dot for a Domain cookie - is
/// exactly the domain given or else the url's host, whose path is exactly
/// the one given (any when none), and whose partition key is exactly the
/// one given, none matching none (FilterCookies). So a url, or a domain
/// without a dot, deletes host-only cookies alone (the probe). Each
/// deletion is told to the jar's hearers.
pub fn delete(arena: Allocator, jar: *CookieJar, params: N.deleteCookies.Params) !?DeleteRefusal {
    // Chrome answers the first refusal and then also finds no http(s) url
    // (its handler does not return there): the command deletes nothing.
    if (params.url == null and params.domain == null) return .no_url_or_domain;
    var normalized_domain = params.domain orelse "";
    if (normalized_domain.len == 0) {
        const source = (try parseUrl(arena, params.url orelse "")) orelse return .url_not_http;
        if (!std.mem.eql(u8, source.scheme, "http") and !std.mem.eql(u8, source.scheme, "https")) return .url_not_http;
        normalized_domain = source.host;
    }
    const path = params.path orelse "";
    jar.lock();
    defer jar.unlock();
    var index: usize = 0;
    while (index < jar.cookies.items.len) {
        const cookie = &jar.cookies.items[index];
        const matches = std.mem.eql(u8, cookie.name, params.name) and
            domainIs(cookie, normalized_domain) and
            (path.len == 0 or std.mem.eql(u8, cookie.path, path)) and
            partitionIs(cookie, params.partitionKey);
        if (matches) jar.deleteAt(index) else index += 1;
    }
    return null;
}

/// Network.clearBrowserCookies and Storage.clearCookies: every cookie,
/// each deletion told (CookieManager::DeleteCookies, an empty filter).
pub fn clear(jar: *CookieJar) void {
    jar.lock();
    defer jar.unlock();
    jar.deleteAll();
}

/// Storage.clearDataForOrigin's and clearDataForStorageKey's: the cookies that the host of `key`'s
/// origin has set for itself, whichever scheme, port and path they are of, in no partition or in the
/// key's own. (StoragePartitionImpl::ClearData's filter: `host_name` and `cookie_partition_key_
/// collection`. One of the whole domain is not of that origin alone, and stays.)
pub fn clearSite(jar: *CookieJar, key: StorageKey) void {
    const site = cookiestore.RequestUrl.of(key.origin) orelse return;
    var partition: cookiestore.PartitionKey = .initBorrowed(key.top_level_site);
    partition.has_cross_site_ancestor = key.has_cross_site_ancestor;
    jar.lock();
    defer jar.unlock();
    jar.removeHost(site.host, partition);
}

/// BuildCookie: the Network.Cookie of `cookie`, its strings in `arena`.
pub fn toProtocol(arena: Allocator, cookie: *const Cookie) !N.Cookie {
    const domain = cookie.domain orelse "";
    return .{
        .name = try arena.dupe(u8, cookie.name),
        .value = try arena.dupe(u8, cookie.value),
        // CanonicalCookie::Domain(): a Domain cookie's with its dot.
        .domain = if (cookie.host_only) try arena.dupe(u8, domain) else try std.fmt.allocPrint(arena, ".{s}", .{domain}),
        .path = try arena.dupe(u8, cookie.path),
        .expires = if (cookie.expiry_time) |ms| @as(f64, @floatFromInt(ms)) / 1000.0 else -1,
        // net::cookie_util::NameValueSizeBytes.
        .size = @intCast(cookie.name.len + cookie.value.len),
        .httpOnly = cookie.http_only,
        .secure = cookie.secure,
        .session = cookie.expiry_time == null,
        // BuildCookieSameSite: none for an unspecified SameSite.
        .sameSite = switch (cookie.same_site) {
            .strict => .Strict,
            .lax => .Lax,
            .none => .None,
            .unset => null,
        },
        .priority = switch (cookie.priority) {
            .low => .Low,
            .medium => .Medium,
            .high => .High,
        },
        .sourceScheme = switch (cookie.source_scheme) {
            .unset => .Unset,
            .non_secure => .NonSecure,
            .secure => .Secure,
        },
        .sourcePort = cookie.source_port,
        .partitionKey = if (cookie.partition_key) |key| .{
            .topLevelSite = try arena.dupe(u8, key.top_level_site),
            .hasCrossSiteAncestor = key.has_cross_site_ancestor,
        } else null,
    };
}

// ============================================================================
// Steps
// ============================================================================

/// A URL as the cookie steps read it: its scheme, its serialized host
/// ("" for none), the port it names (null for its scheme's default or
/// none), and its path.
const ParsedUrl = struct {
    scheme: []const u8,
    host: []const u8,
    port: ?u16,
    path: []const u8,

    /// "scheme://host[:port]path": what cookiestore.RequestUrl.of reads.
    fn serialized(self: ParsedUrl, arena: Allocator) ![]const u8 {
        if (self.port) |port| return std.fmt.allocPrint(arena, "{s}://{s}:{d}{s}", .{ self.scheme, self.host, port, self.path });
        return std.fmt.allocPrint(arena, "{s}://{s}{s}", .{ self.scheme, self.host, self.path });
    }
};

/// `input` by the URL Standard's basic URL parser (GURL's place in Chrome),
/// or null when it does not parse.
fn parseUrl(arena: Allocator, input: []const u8) !?ParsedUrl {
    const record = url.parser.basic_url_parser.parse(arena, input, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    const host: []const u8 = if (record.host) |h| try url.host_serializer.serializeHost(arena, h) else "";
    const path = record.path();
    return .{ .scheme = record.scheme(), .host = host, .port = record.port, .path = if (path.len != 0) path else "/" };
}

/// A cookie path as the URL Standard serializes it: `path` as the path of
/// an http URL (dot segments resolved, the path percent-encode set
/// escaped), a "?" or "#" in it escaped first so it stays in the path.
fn canonicalPath(arena: Allocator, path: []const u8) ![]const u8 {
    var escaped: std.ArrayList(u8) = .empty;
    for (path) |c| switch (c) {
        '?' => try escaped.appendSlice(arena, "%3F"),
        '#' => try escaped.appendSlice(arena, "%23"),
        else => try escaped.append(arena, c),
    };
    const parsed = (try parseUrl(arena, try std.fmt.allocPrint(arena, "http://h{s}", .{escaped.items}))) orelse return path;
    return parsed.path;
}

/// CookiePartitionKey::FromUntrustedInput (loose): the site an http(s)
/// URL `text` is on, or null for text that names no site.
fn topLevelSiteOf(arena: Allocator, text: []const u8) !?[]const u8 {
    const parsed = (try parseUrl(arena, text)) orelse return null;
    if (!std.mem.eql(u8, parsed.scheme, "http") and !std.mem.eql(u8, parsed.scheme, "https")) return null;
    return cookiestore.siteOf(arena, try parsed.serialized(arena));
}

fn secondsToMillis(seconds: f64) i64 {
    return std.math.lossyCast(i64, seconds * 1000.0);
}

const Prefix = enum { none, secure, host_http, http, host };

/// cookie_util::GetCookiePrefix: the first of Chrome's prefixes `name`
/// starts with, ASCII case-insensitively.
fn prefixOf(name: []const u8) Prefix {
    const prefixes = [_]struct { text: []const u8, prefix: Prefix }{
        .{ .text = "__Secure-", .prefix = .secure },
        .{ .text = "__Host-Http-", .prefix = .host_http },
        .{ .text = "__Http-", .prefix = .http },
        .{ .text = "__Host-", .prefix = .host },
    };
    for (prefixes) |p| {
        if (name.len >= p.text.len and std.ascii.eqlIgnoreCase(name[0..p.text.len], p.text)) return p.prefix;
    }
    return .none;
}

/// cookie_util::IsCookiePrefixValid for a cookie made on a URL that is
/// https exactly when the cookie is Secure.
fn prefixValid(name: []const u8, secure: bool, http_only: bool, domain_attribute: bool, path: []const u8) bool {
    const host_valid = secure and std.mem.eql(u8, path, "/") and !domain_attribute;
    return switch (prefixOf(name)) {
        .none => true,
        .secure => secure,
        .host => host_valid,
        .http => secure and http_only,
        .host_http => secure and http_only and host_valid,
    };
}

/// Whether `cookie`'s domain, as CanonicalCookie::Domain() writes it, is
/// `domain` byte for byte.
fn domainIs(cookie: *const Cookie, domain: []const u8) bool {
    const own = cookie.domain orelse "";
    if (cookie.host_only) return std.mem.eql(u8, own, domain);
    return domain.len == own.len + 1 and domain[0] == '.' and std.mem.eql(u8, domain[1..], own);
}

/// FilterCookies' partition test: a key given matches a cookie of that
/// exact key (its topLevelSite as written, and its ancestor bit); none
/// given, a cookie with none.
fn partitionIs(cookie: *const Cookie, key: ?N.CookiePartitionKey) bool {
    const own = cookie.partition_key orelse return key == null;
    const wanted = key orelse return false;
    return std.mem.eql(u8, own.top_level_site, wanted.topLevelSite) and own.has_cross_site_ancestor == wanted.hasCrossSiteAncestor;
}

fn repeated(comptime text: []const u8, comptime times: usize) []const u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        var long: [text.len * times]u8 = undefined;
        for (0..times) |i| @memcpy(long[i * text.len ..][0..text.len], text);
        const done = long;
        return &done;
    }
}

fn expectMade(expected: []const u8, param: Param) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const said = switch (try make(arena.allocator(), param, 1_000)) {
        .refused => |why| @tagName(why),
        .made => |made| try std.fmt.allocPrint(arena.allocator(), "{s}{s}", .{ made.host, made.parsed.cookie.path }),
    };
    std.testing.expectEqualStrings(expected, said) catch |err| {
        std.debug.print("of {f}\n", .{std.json.fmt(param, .{ .emit_null_optional_fields = false })});
        return err;
    };
}

test "a client sets the names and values that a Set-Cookie line can say, and no other" {
    const Case = struct { []const u8, []const u8, bool };
    for (comptime [_]Case{
        .{ "n", "v", true },
        .{ "n", "", true },
        .{ "", "v", true },
        .{ "", "", false },
        // Where the line would be cut: 5.6 steps 2 and 3.
        .{ "a;b", "v", false },
        .{ "n", "v;w", false },
        .{ "a=b", "v", false },
        .{ "n", "a=b", true },
        .{ "n", "=", true },
        // Sent without a name, the text before "=" would be one.
        .{ "", "a=b", false },
        .{ "", "=v", false },
        // What is taken off the ends: step 4.
        .{ " a", "v", false },
        .{ "a ", "v", false },
        .{ "n", "v\t", false },
        .{ "n", " ", false },
        .{ "a b", "v w", true },
        .{ "n", "\u{A0}v", true },
        // Controls, but for a tab inside: step 1.
        .{ "a\tb", "v\tw", true },
        .{ "a\x00b", "v", false },
        .{ "n", "v\nw", false },
        .{ "n", "v\r", false },
        .{ "n", "v\x1Fw", false },
        .{ "n", "v\x7Fw", false },
        .{ "a,b", "\"v", true },
        // Octets, both together: step 5.
        .{ "n", repeated("\u{E9}", 2047), true },
        .{ "n", repeated("\u{E9}", 2047) ++ "v", true },
        .{ "n", repeated("\u{E9}", 2048), false },
        .{ repeated("n", 4096), "", true },
        .{ repeated("n", 4097), "", false },
        // A value without a name does not read as a name with a prefix: 5.7 step 22.
        .{ "", "__secure-x", false },
        .{ "", "__Http-x", false },
        .{ "n", "__Secure-x", true },
        .{ "__Secure", "v", true },
    }) |case| try expectMade(if (case[2]) "a.test/" else "sanitize", .{ .name = case[0], .value = case[1], .domain = "a.test" });
}

test "a cookie's path is one that a line can say and a request can have" {
    const Case = struct { ?[]const u8, []const u8 };
    for (comptime [_]Case{
        .{ null, "a.test/" },
        .{ "", "a.test/" },
        .{ "/a/../b c", "a.test/b%20c" },
        .{ "/a?b#c", "a.test/a%3Fb%23c" },
        .{ "/\u{E9}", "a.test/%C3%A9" },
        .{ "//b/c", "a.test//b/c" },
        .{ "a", "sanitize" },
        .{ " /a", "sanitize" },
        .{ "/a ", "sanitize" },
        .{ "/a;b", "sanitize" },
        // A URL's path loses these, and the cookie would be another path's.
        .{ "/a\tb", "sanitize" },
        .{ "/a\nb", "sanitize" },
        .{ "/" ++ repeated("p", 1023), "a.test/" ++ repeated("p", 1023) },
        .{ "/" ++ repeated("p", 1024), "sanitize" },
        // As long as it is kept.
        .{ "/" ++ repeated(" p", 400), "sanitize" },
    }) |case| try expectMade(case[1], .{ .name = "n", .value = "v", .domain = "a.test", .path = case[0] });
}

test "a cookie's domain is a host: a Domain attribute is one as it stands" {
    const Case = struct { []const u8, []const u8 };
    for (comptime [_]Case{
        .{ "A.Test", "a.test/" },
        .{ ".A.Test", "a.test/" },
        .{ "b\u{FC}cher.test", "xn--bcher-kva.test/" },
        .{ ".[::1]", "[::1]/" },
        .{ "0x7f.1", "127.0.0.1/" },
        .{ "a.test:81", "a.test/" },
        .{ ".a.test:81", "sanitize" },
        .{ ".a.test/x", "sanitize" },
        .{ ".", "sanitize" },
        .{ "..a.test", "sanitize" },
        .{ "a b.test", "sanitize" },
        .{ "1.2.3.999", "sanitize" },
        .{ "." ++ repeated("a.", 600) ++ "test", "sanitize" },
    }) |case| try expectMade(case[1], .{ .name = "n", .value = "v", .domain = case[0] });
}

test "what a prefix promises of a cookie holds for one that a client sets" {
    const none: Param = .{ .name = "", .value = "v", .domain = "a.test" };
    const Case = struct { []const u8, Param };
    for ([_]Case{
        .{ "__secure-x", .{ .name = "", .value = "", .secure = true } },
        .{ "__HOST-x", .{ .name = "", .value = "", .secure = true, .path = "/" } },
        .{ "__Host-x", .{ .name = "", .value = "", .secure = true, .path = "" } },
        .{ "__Http-x", .{ .name = "", .value = "", .secure = true, .httpOnly = true, .path = "/p" } },
        .{ "__Host-Http-x", .{ .name = "", .value = "", .secure = true, .httpOnly = true } },
    }) |case| {
        var param = case[1];
        param.name = case[0];
        param.value = none.value;
        param.domain = none.domain;
        try expectMade(if (param.path != null and param.path.?.len > 1) "a.test/p" else "a.test/", param);
        param.secure = false;
        try expectMade("sanitize", param);
    }
    // Not with a Domain attribute, though an address or a public suffix keeps none; not with another path, though it comes to "/".
    for ([_][]const u8{ ".a.test", ".127.0.0.1", ".com" }) |domain| try expectMade("sanitize", .{ .name = "__Host-x", .value = "v", .domain = domain, .secure = true });
    for ([_][]const u8{ "/p", "/./" }) |path| try expectMade("sanitize", .{ .name = "__Host-x", .value = "v", .domain = "a.test", .secure = true, .path = path });
    try expectMade("sanitize", .{ .name = "__Host-Http-x", .value = "v", .domain = "a.test", .secure = true });
    // A cookie of one partition is Secure.
    const site: N.CookiePartitionKey = .{ .topLevelSite = "https://b.test", .hasCrossSiteAncestor = true };
    try expectMade("a.test/", .{ .name = "n", .value = "v", .domain = "a.test", .secure = true, .partitionKey = site });
    try expectMade("sanitize", .{ .name = "n", .value = "v", .domain = "a.test", .partitionKey = site });
}

test "a cookie is kept for 400 days at the most" {
    const now: i64 = 1_800_000_000_000;
    const Case = struct { ?i64, ?i64 };
    for ([_]Case{ .{ null, null }, .{ -1, null }, .{ 0, 0 }, .{ 1_800_086_400, 1_800_086_400_000 }, .{ 1_834_560_000, 1_834_560_000_000 }, .{ 1_834_560_001, 1_834_560_000_000 }, .{ std.math.maxInt(i64), 1_834_560_000_000 } }) |case| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const outcome = try make(arena.allocator(), .{ .name = "n", .value = "v", .domain = "a.test", .expires = if (case[0]) |seconds| .{ .integer = seconds } else null }, now);
        try std.testing.expectEqual(case[1], outcome.made.parsed.cookie.expiry_time);
    }
}

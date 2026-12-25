//! Mixed Content Level 2: URL authentication, settings restrictions, and
//! request/response checks. The client restriction is captured in the
//! request; this module never consults a live realm or document.
//!
//! https://w3c.github.io/webappsec-mixed-content/
const std = @import("std");
const parser = @import("basic_parser");
const serializer = @import("url_serializer");
const origin = @import("origin");
const URLRecord = @import("url_record").URLRecord;
const trust = @import("referrer_policy").determine_referrer.isPotentiallyTrustworthyOrigin;
const urlParts = @import("algorithms/csp_check.zig").urlParts;
const Request = @import("internal/request.zig").InternalRequest;
const address_space = @import("network/address_space.zig");
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.mixed_content);

/// Mixed Content 2's a priori authenticated URL, using Secure Contexts 3.2.
/// Invalid URLs are not authenticated; allocation failure propagates.
pub fn isAPrioriAuthenticated(allocator: Allocator, url: []const u8) error{OutOfMemory}!bool {
    var record = parser.parse(allocator, url, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    defer record.deinit();
    // 3.2 steps 1-2: local documents never introduce a network downgrade.
    if (std.mem.eql(u8, record.scheme(), "about") and record.has_opaque_path) {
        const path = record.path();
        if (std.mem.eql(u8, path, "blank") or std.mem.eql(u8, path, "srcdoc")) return true;
    }
    if (std.mem.eql(u8, record.scheme(), "data")) return true;
    // 3.2 step 3: use the URL's origin, including a blob's creator origin.
    return recordOriginIsTrustworthy(allocator, &record);
}

/// Secure Contexts 3.1 for a serialized settings origin. An opaque origin
/// is not a trustworthy origin, even when its document has a local URL.
pub fn isOriginAuthenticated(allocator: Allocator, serialized: []const u8) error{OutOfMemory}!bool {
    if (serialized.len == 0 or std.mem.eql(u8, serialized, "null")) return false;
    var record = parser.parse(allocator, serialized, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    defer record.deinit();
    return recordOriginIsTrustworthy(allocator, &record);
}

fn recordOriginIsTrustworthy(allocator: Allocator, record: *const URLRecord) error{OutOfMemory}!bool {
    // Secure Contexts 3.1 step 6: Crane trusts resources delivered from disk.
    if (std.mem.eql(u8, record.scheme(), "file")) return trust("file", "");
    var value = origin.getOrigin(allocator, record) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    defer value.deinit(allocator);
    // 3.1 steps 1-2: the tuple predicate requires a tuple origin.
    if (value == .opaque_origin) return false;
    const serialized = value.serialize(allocator) catch return error.OutOfMemory;
    defer allocator.free(serialized);
    const parts = urlParts(serialized);
    return trust(parts.scheme, parts.host orelse "");
}

/// Whether an environment settings object whose origin is `serialized`
/// restricts mixed content: whether its scheme is https. "Does settings
/// prohibit mixed security contexts?" (Mixed Content 4.3) asks it of the
/// settings object's own origin (step 1) and of each ancestor document's
/// (step 2.2.1): Window's and WorkerGlobalScope's settings answers.
///
/// Deviation, stated (golden rule 2; docs/deviations.md): the text asks
/// whether the origin is potentially trustworthy, which http://localhost and a
/// file are too, so a page of a developer's own machine was refused every
/// plain http image, frame, script and fetch from another host. What the rule
/// protects is a page that came over an authenticated channel and says so -
/// the padlock - and that is an https page; one of http://localhost promises
/// nothing that http content would break. The three browsers ask for the
/// scheme: Blink MixedContentChecker::IsMixedContent
/// (core/loader/mixed_content_checker.cc at 83775d1086d6, through
/// SchemeRegistry::ShouldTreatURLSchemeAsRestrictingMixedContent, which holds
/// https), Gecko nsMixedContentBlocker::ShouldLoad's parentIsHttps
/// (dom/security/nsMixedContentBlocker.cpp at 76999b441132), WebKit's
/// isMixedContent (loader/MixedContentChecker.cpp at c1666fc1689e).
pub fn originRestrictsMixedContent(serialized: []const u8) bool {
    return std.mem.startsWith(u8, serialized, "https://");
}

/// Local Network Access 3.1.1, the step that "fetch" gets: a request to
/// `http://192.168.1.1/` or `http://printer.local/`, whose host says that it
/// is of the local network, has that as its target IP address space. Such a
/// server has no certificate to offer, so mixed content's rules let the
/// request go (3.2), and nobody has to believe the name: the connection must
/// be to an address of that space (network/address_space.zig `Reach.named`).
///
/// Asked of a request that those rules hold back alone, which the
/// specification does of each: a page of http://localhost may as well fetch
/// from a `.local` name that has a public address.
pub fn nameLocalTarget(request: *Request) error{OutOfMemory}!void {
    if (!request.prohibits_mixed_security_contexts or request.target_address_space != null or request.destination == .document) return;
    const url = request.currentUrl();
    if (!std.mem.startsWith(u8, url, "http://") and !std.mem.startsWith(u8, url, "ws://")) return;
    const parts = @import("cookiestore").RequestUrl.of(url) orelse return;
    const overrides = if (request.network) |network| network.address_overrides else &.{};
    if (address_space.ofHost(parts.host, portOf(url), overrides) == .local) request.target_address_space = .local;
}

/// The port of a serialized "http" or "ws" URL.
fn portOf(url: []const u8) u16 {
    const rest = url[std.mem.indexOf(u8, url, "://").? + 3 ..];
    const authority = rest[0 .. std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len];
    const colon = std.mem.lastIndexOfScalar(u8, authority, ':') orelse return 80;
    return std.fmt.parseUnsigned(u16, authority[colon + 1 ..], 10) catch 80;
}

/// Mixed Content 4.1, called after UIR and before request blocking.
/// Updates only the current URL; the request keeps its client snapshot.
pub fn upgradeRequest(request: *Request) error{OutOfMemory}!void {
    // 1.3-1.5. All of these conditions leave the request unchanged. Local
    // Network Access 3.2 adds one: a target on the local network.
    if (!request.prohibits_mixed_security_contexts or request.target_address_space != null) return;
    switch (request.destination) {
        .image => if (request.initiator == .imageset) return,
        .audio, .video => {},
        else => return,
    }
    const url = request.currentUrl();
    // 1.1. Potentially trustworthy URLs need no upgrade.
    if (try isAPrioriAuthenticated(request.allocator, url)) return;
    var record = parser.parse(request.allocator, url, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return,
    };
    defer record.deinit();
    // 1.2. A parsed IP-address host is not autoupgraded.
    if (record.host) |host| switch (host) {
        .ipv4, .ipv6 => return,
        else => {},
    };
    // 2. Change http to https. Parsing first makes an explicit HTTP default
    // port null. Keep every other port, including an explicit 443; this is
    // a direct scheme change, not the script-facing URL.protocol setter.
    if (!std.mem.eql(u8, record.scheme(), "http")) return;
    const normalized = serializer.serialize(request.allocator, &record, false) catch return error.OutOfMemory;
    defer request.allocator.free(normalized);
    const upgraded = try std.mem.concat(request.allocator, u8, &.{ "https", normalized[4..] });
    const last = &request.url_list.items[request.url_list.items.len - 1];
    log.warn("upgraded mixed content {s} to {s}", .{ url, upgraded });
    request.allocator.free(last.*);
    last.* = upgraded;
}

/// Mixed Content 4.4. Crane's document destination denotes a top-level
/// navigation; nested navigations use iframe/frame/object/embed.
pub fn shouldBlockRequest(request: *const Request) error{OutOfMemory}!bool {
    if (!try shouldBlockRequestAt(request, request.currentUrl())) return false;
    log.warn("blocked mixed content request {s}", .{request.currentUrl()});
    return true;
}

/// The same request check at an effective URL, without changing the request
/// or reporting a block. Used by Beacon's pre-dispatch UIR acceptance probe.
pub fn shouldBlockRequestAt(request: *const Request, url: []const u8) error{OutOfMemory}!bool {
    // 1.1, 1.4. No mixed-content override (1.3) is configured by this UA.
    if (!request.prohibits_mixed_security_contexts or request.destination == .document) return false;
    // Local Network Access 3.2: "request's target IP address space is local"
    // is allowed; Chrome has "loopback" beside it, as a name of its own that a
    // program on this machine is behind has no certificate either.
    if (request.target_address_space != null) return false;
    // 1.2. A priori authenticated URLs are allowed.
    if (try isAPrioriAuthenticated(request.allocator, url)) return false;
    // 2. Blocked.
    return true;
}

/// Mixed Content 4.5, using the internal response's URL. Fetch supplies the
/// current request URL when step 16 would fill an empty response URL list.
pub fn shouldBlockResponse(request: *const Request, response_url: []const u8) error{OutOfMemory}!bool {
    // 1.1, 1.4. Top-level navigation remains allowed. No override (1.3).
    if (!request.prohibits_mixed_security_contexts or request.destination == .document) return false;
    // It came from where the request said (Local Network Access 3.2).
    if (request.target_address_space != null) return false;
    // 1.2. Authenticate the response, independently of the request's URL.
    if (try isAPrioriAuthenticated(request.allocator, response_url)) return false;
    // 2. Blocked.
    log.warn("blocked mixed content response {s}", .{response_url});
    return true;
}

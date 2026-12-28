//! What a page's request will need of its server, made before the page asks for anything there: the connection (HTML's link type "preconnect") or the address of
//! its name ("dns-prefetch").
//!
//! There is no request: nothing of the page's leaves, no response comes, and nobody is told of its end. HTML says only "obtain a connection" (Fetch 2.6) with
//! the document's network partition key. It goes to a server because a page said so, though, and is held to what would refuse a request there: the page's
//! policy, a port no page may use, mixed content, and a client that refuses the address, has the network off, or decides by itself what each request does.
//!
//! Its connection key is that of the requests to come, credentials included; one for a script or a font with another credentials mode has another. The browsers
//! do the same: Chrome (third_party/blink/renderer/core/loader/preload_helper.cc PreconnectIfNeeded, `allow_credentials`), Firefox
//! (netwerk/base/nsIOService.cpp SpeculativeConnect, whose channel is an anonymous one for crossorigin) and Safari (Source/WebCore/loader/LinkLoader.cpp
//! preconnectIfNeeded, `storageCredentialsPolicy`).
//!
//! What a page can do with it is bounded. It has twenty of each under way at most (`Port.max_early`, network/scheduler.zig), its connections are among the 256
//! that a Browser keeps, and the address that one leads to is held to the page's reach as a request's is (network/address_space.zig). One that nobody takes is
//! closed as every connection that is kept, two minutes later (`NetworkContext.Keeping`): Chrome takes 60 seconds for one that was never used
//! (net/socket/client_socket_pool_manager.cc unused_idle_socket_timeout) and 300 for another, Firefox 5 and 115 (netwerk/protocol/http/nsHttpConnection.cpp,
//! `mIdleTimeout` until a first request is over), and Safari's number is CFNetwork's, whose code cannot be read. One number does: a page that is slow to need
//! what it named is the page that needs it, and a server closes what is too long for it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const internal_request = @import("../internal/request.zig");
const InternalRequest = internal_request.InternalRequest;
const network = @import("../network/root.zig");
const main_fetch = @import("main_fetch.zig");
const http_fetch = @import("http_fetch.zig");
const mixed_content = @import("../mixed_content.zig");
const csp_check = @import("csp_check.zig");
const scheme_fetch = @import("scheme_fetch.zig");
const AgentFetches = @import("async_fetch.zig").AgentFetches;

/// `early` for the server of `request`'s URL. `request` says who asks (Fetch "populate request from client") and with which credentials (its mode and
/// credentials mode); it is the caller's.
pub fn start(allocator: Allocator, request: *InternalRequest, fetches: *AgentFetches, early: network.NetworkRequest.Early) !void {
    if (network.observer.forAgent(request, &fetches.observer)) |o| {
        if (o.refuses_request) |refuses| if (refuses(o.context, request)) return;
        if (o.decides_requests) |decides| if (decides(o.context)) return;
    }
    // Main fetch steps 5 to 7, as far as they are about where a request goes.
    try main_fetch.upgradeRequestToPotentiallyTrustworthyUrl(request);
    if (!scheme_fetch.isHttpScheme(schemeOf(request.currentUrl()))) return;
    try mixed_content.nameLocalTarget(request);
    if (try mixed_content.shouldBlockRequest(request)) return;
    if (main_fetch.shouldBlockDueToBadPort(request)) return;
    // CSP 6.7.2.2: a resource hint is governed by the servers that any of a policy's directives allows. A server has no path, and CSP leaves a source's path
    // out of account where it cannot be known: for a URL that a redirect led to (6.7.2.8 step 6).
    request.initiator = .prefetch;
    request.redirect_count = 1;
    if (csp_check.shouldRequestBeBlocked(request)) return;
    if ((try http_fetch.networkConditionsOf(allocator, request)).offline) return;
    // HTML "preconnect" step 7: a cross-origin one whose crossorigin is Anonymous has no credentials, as the response tainting of such a request says.
    if (request.mode == .cors and !try request.currentUrlIsSameOrigin()) request.response_tainting = .cors;
    var asked = try http_fetch.buildNetworkRequest(allocator, request, &.{});
    defer http_fetch.freeNetworkRequest(allocator, asked);
    asked.early = early;
    try fetches.scheduler.startEarly(&asked, &http_fetch.routeOf(request));
}

fn schemeOf(url: []const u8) []const u8 {
    return url[0 .. std.mem.indexOfScalar(u8, url, ':') orelse 0];
}

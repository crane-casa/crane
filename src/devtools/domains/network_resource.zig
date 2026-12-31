//! Network.loadNetworkResource (GitHub #1001): the browser loads a URL for a client as a
//! frame of the page asks for it, and hands the bytes over as a stream (IO.read;
//! streams.zig). Playwright reads the body of a prefetched resource so, out of the HTTP
//! cache, and a debugger reads its source maps.
//!
//! Chrome's NetworkHandler::LoadNetworkResource (content/browser/devtools/protocol/
//! network_handler.cc, Chrome 160.0.8195.19; BSD-3, reproduced, not copied): its checks,
//! their order and its words. The answers were asked of it
//! (wpt-results/lanes/cmds1/evidence/load/).
//!
//! The request has the frame's origin, its cookies, its Content Security Policy and its
//! cache, and what the tab's requests say of the user agent, which Chrome's does not
//! (docs/deviations.md). It is the client's, not the page's: no service worker answers
//! it, no check of CORS, of an opaque response or of mixed content keeps its bytes back,
//! nobody hears of it - no Network event, no resource timing, no violation - and it goes
//! on when its frame has gone.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dom = @import("dom");
const invariant = @import("invariant");
const fetch = @import("fetch");
const url = @import("url");
const PageSession = @import("../page_session.zig").PageSession;
const dispatch = @import("../dispatch.zig");
const frames = @import("../frames.zig");
const network_events = @import("../network_events.zig");
const protocol = @import("../protocol/root.zig");

const N = protocol.Network;
const AsyncFetch = fetch.algorithms.AsyncFetch;
const InternalRequest = fetch.internal.InternalRequest;
const NetError = fetch.internal.response.NetError;
const Reply = dispatch.Reply(N.loadNetworkResource);

pub fn loadNetworkResource(session: *PageSession, params: N.loadNetworkResource.Params, reply: Reply) !void {
    const arena = session.arena.?;
    const parsed = url.parser.basic_url_parser.parse(arena, params.url, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return session.failWithCode(.invalid_params, "The url must be valid"),
    };
    const unsupported = "Unsupported URL scheme";
    if (std.mem.eql(u8, parsed.scheme(), "file")) return session.failWithCode(.invalid_params, unsupported);
    const frame_id = params.frameId orelse return session.failWithCode(.invalid_params, "Parameter frameId must be provided for frame targets");
    const window = if (frames.frameNamed(session, frame_id)) |frame| frames.windowOf(frame) else null;
    const global = window orelse return session.failWithCode(.invalid_params, "Frame not found");

    const request = try requestOf(global, parsed.text, params.options);
    var owned: ?*InternalRequest = request;
    defer if (owned) |unsent| unsent.deinit();
    if (fetch.algorithms.csp_check.shouldRequestBeBlocked(request)) return session.fail("CSP violation");
    if (!std.mem.startsWith(u8, parsed.scheme(), "http")) return session.failWithCode(.invalid_params, unsupported);

    const loads = &session.states.Network.loads;
    try loads.ensureUnusedCapacity(session.allocator, 1);
    const load = try session.allocator.create(Load);
    errdefer session.allocator.destroy(load);
    load.* = .{ .session = session, .reply = reply };
    // The request is the fetch's, whether it starts or not.
    owned = null;
    load.fetch = try AsyncFetch.start(global.ctx.allocator, request, .{}, dom.agent_fetches.of(global.ctx), load.client());
    loads.appendAssumeCapacity(load);
}

/// The request of a client for `location`, in the frame of Window `global`.
fn requestOf(global: *@import("runtime").Instance, location: []const u8, options: N.LoadNetworkResourceOptions) !*InternalRequest {
    const request = try InternalRequest.init(global.ctx.allocator, location);
    errdefer request.deinit();
    request.mode = .no_cors;
    request.credentials_mode = if (options.includeCredentials) .include else .same_origin;
    request.cache_mode = if (options.disableCache) .reload else .default;
    request.service_workers_mode = .none;
    request.is_devtools_load = true;
    request.setReferrer(.no_referrer);
    var client = try dom.global_settings.requestClient(global);
    defer client.deinit();
    try fetch.internal.populateRequestFromClient(request, client.request);
    // The tab's user agent, and the headers that a client adds, by value: the request is
    // not the frame's to end. Without them a response that varies with one is not the one
    // of the cache.
    const said = fetch.algorithms.http_fetch.userAgentOverrideOf(request);
    try request.setOverrideSnapshotWithNetwork(said.user_agent, said.accept_language, said.extra_headers, said.network_rules);
    try request.setOverrideSnapshotUserAgentMetadata(said.user_agent_metadata);
    request.traversable_for_user_prompts = .no_traversable;
    request.prohibits_mixed_security_contexts = false;
    request.csp_violation_reporter = null;
    request.integrity_violation_reporter = null;
    request.coep_violation_reporter = null;
    request.timing_reporter = null;
    request.document_resources = null;
    return request;
}

/// A load on its way, one of its session's (network.zig `State.loads`).
pub const Load = struct {
    session: *PageSession,
    reply: Reply,
    fetch: ?*AsyncFetch = null,

    fn client(self: *Load) AsyncFetch.Client {
        return .{ .context = self, .done = done, .alive = alive, .gone = gone };
    }

    fn of(context: *anyopaque) *Load {
        return @ptrCast(@alignCast(context));
    }

    /// Until its session ends (`endAll`), whatever becomes of the page.
    fn alive(_: *anyopaque) bool {
        return true;
    }

    fn gone(context: *anyopaque) void {
        of(context).end(.{ .success = false, .netError = numberOf(.aborted), .netErrorName = NetError.aborted.text() });
    }

    fn done(context: *anyopaque, outcome: fetch.algorithms.FetchError!fetch.algorithms.FetchResult) void {
        const load = of(context);
        // A redirect that the frame's policy refuses.
        const by_policy = if (load.fetch.?.job.request.refusal) |refusal| refusal.rule == .csp else false;
        var result = outcome catch return load.end(failure(.failed));
        defer result.deinit();
        const response = result.response;
        if (response.response_type == .@"error") return load.end(failure(if (by_policy) .blocked_by_csp else response.net_error));
        load.answer(response) catch load.end(failure(.failed));
    }

    /// `response` has come, with all of its body.
    fn answer(self: *Load, response: *const fetch.internal.InternalResponse) !void {
        // `end` frees the load.
        const session = self.session;
        const side = session.side.?;
        var head = try network_events.Head.of(session.allocator, response);
        defer head.deinit(session.allocator);
        const succeeded = fetch.internal.isOkStatus(response.status);
        var said: N.LoadNetworkResourcePageResult = .{ .success = succeeded, .httpStatusCode = @floatFromInt(response.status), .headers = .{ .object = head.headers } };
        var buffer: [20]u8 = undefined;
        if (succeeded) {
            const bytes = try side.allocator.dupe(u8, if (response.body) |body| body.getBytes() else "");
            const handle = try side.streams.add(side.allocator, session.tab, bytes);
            said.stream = std.fmt.bufPrint(&buffer, "{d}", .{handle}) catch |err| invariant.unexpected(err, @src());
        } else {
            said.netError = -379;
            said.netErrorName = "net::ERR_HTTP_RESPONSE_CODE_FAILURE";
        }
        self.end(said);
    }

    /// The client hears `said`, and the load is over.
    fn end(self: *Load, said: N.LoadNetworkResourcePageResult) void {
        const session = self.session;
        const loads = &session.states.Network.loads;
        for (loads.items, 0..) |one, i| if (one == self) {
            _ = loads.swapRemove(i);
            break;
        };
        self.reply.ok(.{ .resource = said });
        session.allocator.destroy(self);
    }
};

/// `session` has ended: so have its loads, unanswered.
pub fn endAll(session: *PageSession) void {
    const loads = &session.states.Network.loads;
    for (loads.items) |load| {
        load.fetch.?.terminate();
        load.reply.drop();
        session.allocator.destroy(load);
    }
    loads.clearAndFree(session.allocator);
}

fn failure(why: NetError) N.LoadNetworkResourcePageResult {
    return .{ .success = false, .netError = numberOf(why), .netErrorName = why.text() };
}

/// Chromium's number of `why` (net/base/net_error_list.h).
fn numberOf(why: NetError) f64 {
    return switch (why) {
        .failed => -2,
        .aborted => -3,
        .file_not_found => -6,
        .timed_out => -7,
        .access_denied => -10,
        .blocked_by_client => -20,
        .blocked_by_response => -27,
        .blocked_by_csp => -30,
        .blocked_by_orb => -32,
        .connection_closed => -100,
        .connection_reset => -101,
        .connection_refused => -102,
        .connection_aborted => -103,
        .connection_failed => -104,
        .name_not_resolved => -105,
        .internet_disconnected => -106,
        .ssl_protocol_error => -107,
        .address_unreachable => -109,
        .tunnel_connection_failed => -111,
        .proxy_connection_failed => -130,
        .socks_connection_failed => -120,
        .connection_timed_out => -118,
        .cert_authority_invalid => -202,
        .invalid_url => -300,
        .too_many_redirects => -310,
        .unsafe_port => -312,
        .invalid_chunked_encoding => -321,
        .empty_response => -324,
        .content_decoding_failed => -330,
        .invalid_auth_credentials => -338,
        .content_length_mismatch => -354,
        .incomplete_chunked_encoding => -355,
        .invalid_http_response => -370,
        .blocked_by_local_network_access_checks => -385,
    };
}

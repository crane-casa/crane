//! HTTP Fetch Algorithm - WHATWG Fetch Specification
//!
//! This module implements the HTTP fetch algorithm that handles
//! HTTP(S) requests.
//!
//! Spec: https://fetch.spec.whatwg.org/#http-fetch
//!
//! The HTTP fetch algorithm:
//! 1. Let request be fetchParams's request
//! 2. Let response be null
//! 3. If request's service-workers mode is 'all', handle service worker
//! 4. If response is null, run HTTP-redirect fetch or HTTP-network-or-cache fetch
//! 5. If CORS flag and response is not a network error, run CORS check

const std = @import("std");
const Hook = @import("process").Hook;
const Allocator = std.mem.Allocator;
const internal_response = @import("../internal/response.zig");
const origins = @import("../internal/origins.zig");
const validation = @import("../internal/validation.zig");
const HeaderList = @import("../internal/header_list.zig").HeaderList;
const referrer_policy = @import("referrer_policy");
const content_coding = @import("../content_coding/root.zig");
const csp_check = @import("csp_check.zig");
const InternalResponse = internal_response.InternalResponse;
const ResponseType = internal_response.ResponseType;
const internal_request = @import("../internal/request.zig");
const Refusal = @import("../internal/refusal.zig").Refusal;
const InternalRequest = internal_request.InternalRequest;
const RedirectMode = internal_request.RedirectMode;
const CredentialsMode = internal_request.CredentialsMode;
const fetch_params = @import("../internal/fetch_params.zig");
const FetchParams = fetch_params.FetchParams;
const network = @import("../network/root.zig");
const NetworkRequest = network.NetworkRequest;
const NetworkResponse = network.NetworkResponse;
const NetworkError = network.NetworkError;
const clock = @import("clock");
const BodyPipe = @import("../internal/body_pipe.zig").BodyPipe;
const service_worker_fetch = @import("../internal/service_worker_fetch.zig");
const cookies = @import("cookies.zig");
const cross_origin_policies = @import("../internal/cross_origin_policies.zig");
const clear_site_data = @import("clear_site_data.zig");
const fetch_metadata = @import("fetch_metadata.zig");
const user_agent = @import("../internal/user_agent.zig");
const http_cache = @import("../cache/transaction.zig");
const orb = @import("orb.zig");

// URL Standard, for a redirect's location URL. The same three modules `xhr`
// takes for `open()` - `url`'s root re-exports neither the serializer nor a
// plain `parse`.
const url_record = @import("url_record");
const basic_parser = @import("basic_parser");
const url_serializer = @import("url_serializer");

/// Error types for HTTP fetch.
pub const HttpFetchError = error{
    OutOfMemory,
    NetworkError,
    CorsError,
};

/// HTTP fetch result.
pub const HttpFetchResult = struct {
    response: *InternalResponse,
};

/// Options for HTTP fetch. Main fetch passes none; cookies are the
/// request's jar's (`InternalRequest.cookie_jar`).
pub const HttpFetchOptions = struct {
    is_authentication_fetch: bool = false,
    /// Borrowed from the FetchJob, which owns the challenge across the retry.
    authentication_realm: ?[]const u8 = null,
    /// HTTP-network-or-cache fetch's isNewConnectionFetch: this run is step
    /// 17's retry of a 421, sent on a new connection (HTTP-network fetch's
    /// forceNewConnection) and never retried again.
    is_new_connection_fetch: bool = false,
    /// The username and password the end user gave at step 15.3.2's prompt
    /// (a host answering it: CDP's Fetch.continueWithAuth
    /// ProvideCredentials), which the authentication fetch sends - where
    /// the spec sets them on the request's current URL (15.3.3-4), kept
    /// beside it so the URL the page sees carries none, as in every
    /// browser. Borrowed from the FetchJob.
    prompted: ?Credentials = null,
    /// Step 26 may wait for a response of the request's cache key that
    /// another fetch is bringing (HttpNetworkStart.wait; GitHub #570): the
    /// driver asks again every turn of its loop. A blocking fetch cannot.
    may_wait_for_cache: bool = false,
    /// Somebody may hold the request before it goes (Observer.may_hold): it
    /// is refused as off line (NetworkRequest.offline; GitHub #1705), and
    /// answered from the HTTP cache (`Network.stored`; #2318), only once it
    /// has been let go.
    may_be_held: bool = false,
};

/// A username and password (borrowed).
pub const Credentials = struct {
    username: []const u8,
    password: []const u8,
};

/// What HTTP fetch does with the response HTTP-network-or-cache fetch gave it.
pub const HttpFetchNext = union(enum) {
    /// HTTP fetch returns this response.
    response: *InternalResponse,
    /// HTTP-redirect fetch reached its steps 20-22: run main fetch again with
    /// recursive true, then `httpRedirectFetchFinish` on what it returns -
    /// which HTTP fetch then returns.
    recursive_main_fetch,
    /// Step 6 "manual" for a navigate request: this redirect response (taken)
    /// is HTTP fetch's response, as it is, and the fetch controller's next
    /// manual redirect steps are to run HTTP-redirect fetch given fetchParams
    /// and it - the caller keeps what they need (FetchJob
    /// .processNextManualRedirect, which HTML's navigation calls).
    manual_redirect: *InternalResponse,
};

/// HTTP fetch, from the point HTTP-network-or-cache fetch has returned
/// `response`, whose ownership passes in.
///
/// HTTP fetch runs in two halves around the network: before it is
/// `httpNetworkOrCacheFetchStart`, and between them `fetch_job.zig` performs
/// the request, blocking or on the event loop, and hands the result to
/// `httpNetworkFetchFinish`.
///
/// Per Fetch spec §4.6:
/// 1. Let request be fetchParams's request
/// 2. Let response be null
/// 3. If request's service-workers mode is 'all'...
/// 4. If response is null:
///    - the network or the cache is asked for it (HTTP-network-or-cache fetch)
/// 5. A response to a CORS request is let through by the CORS check
pub fn httpFetchFinish(
    allocator: Allocator,
    params: *FetchParams,
    options: HttpFetchOptions,
    response: *InternalResponse,
) HttpFetchError!HttpFetchNext {
    // Step 3 - a service worker - ran before the network was asked
    // (`handleFetchStart`); this response is the network's. Step 4.4, the
    // opaque-response-safelist check, ran before this too: the caller asks
    // `safelistCheckFor` - which may need the body still arriving - and
    // comes here once it allowed the response (`safelistBlocked` when not).
    _ = options;
    return safelistChecked(allocator, params, response);
}

/// HTTP fetch step 4.4 for `response` (whatwg/fetch#1755 at dacc8c933b;
/// orb.zig says what the check is and what the engines do):
///
/// "If request's response tainting is "opaque", request's destination is not
/// "webidentity", and either response's status is not a redirect status or
/// response's location URL given request's current URL's fragment is null,
/// then:
///   1. If request's initiator type is "beacon" or "ping", then set
///      response's body to null and disregard any enqueuing toward it (if
///      any).
///   2. Otherwise, if the opaque-response-safelist check given request and
///      response returns false, then: [fetch(): a null body; else a network
///      error - `safelistBlocked`]."
///
/// `.allowed` where the step does not apply. A body that is all there - a
/// stored response's, the blocking driver's, none - is checked through;
/// one still arriving is checked as far as its head, and `.first_bytes`
/// asks the caller for the rest (orb.checkFirstBytes, orb.checkWholeBody).
/// Then `httpFetchFinish` (allowed) or `safelistBlocked`.
pub fn safelistCheckFor(allocator: Allocator, request: *const InternalRequest, response: *InternalResponse, parser: ?orb.ScriptParser) HttpFetchError!orb.Next {
    if (isNetworkError(response)) return .allowed;
    if (!safelistCheckMayApply(request)) {
        // 1 for beacon and ping, below: their bodies go unchecked.
        if (request.response_tainting == .@"opaque" and request.destination != .webidentity) dropIgnoredBody(request, response);
        return .allowed;
    }
    // "A redirect that will be followed is not checked here, as the
    // response it leads to will be": a location URL (or a failure, which
    // HTTP-redirect fetch turns into a network error) leaves it to that.
    if (internal_response.isRedirectStatus(response.status)) {
        const location = locationUrl(allocator, response, request.currentUrl()) catch |err| switch (err) {
            error.OutOfMemory => return HttpFetchError.OutOfMemory,
            else => return .allowed,
        };
        if (location) |l| {
            allocator.free(l);
            return .allowed;
        }
    }
    // 2. The check.
    if (response.body) |body| if (body.pipe != null) {
        return orb.checkHead(allocator, request, response) catch return HttpFetchError.OutOfMemory;
    };
    const bytes: ?[]const u8 = if (response.body) |body| body.getBytes() else null;
    const allowed = orb.checkWhole(allocator, request, response, bytes, parser) catch return HttpFetchError.OutOfMemory;
    return if (allowed) .allowed else .blocked;
}

/// Whether step 4.4 may block a response of `request` - so whether the HTTP
/// cache holds its store for the answer (cache/transaction.zig
/// `AfterNetwork.hold`): its response tainting is "opaque", its destination
/// is not "webidentity", and its initiator type is neither "beacon" nor
/// "ping". A redirect the request follows is not checked; its held store is
/// committed as HTTP fetch goes on. A client of the browser reads what no page
/// may (is_devtools_load; Chrome's `is_orb_enabled` for DevTools' loader
/// factory). Nor is a download's response checked, which goes to a file and not
/// to the page that asked (html.downloads): no browser checks one, whose
/// requests are the browser process's.
pub fn safelistCheckMayApply(request: *const InternalRequest) bool {
    if (request.response_tainting != .@"opaque" or request.destination == .webidentity) return false;
    if (request.is_devtools_load or request.initiator == .download) return false;
    if (request.initiator_type) |initiator| if (initiator == .beacon or initiator == .ping) return false;
    return true;
}

/// Step 4.4.1: "If request's initiator type is "beacon" or "ping", then set
/// response's body to null and disregard any enqueuing toward it (if any)" -
/// "The response bodies of beacon and hyperlink auditing requests are
/// ignored, so there is no need to block them." Letting the body go stops
/// its transfer.
fn dropIgnoredBody(request: *const InternalRequest, response: *InternalResponse) void {
    const initiator = request.initiator_type orelse return;
    if (initiator == .beacon or initiator == .ping) dropBody(response);
}

/// Step 4.4.2's block of `response` (taken): "1. If request's initiator type
/// is "fetch", then set response's body to null and disregard any enqueuing
/// toward it (if any). 2. Otherwise, return a network error." - for
/// `fetch()`, "so that the returned promise does not reject where it would
/// have resolved before". Either way the body goes, and with it the transfer
/// bringing it: its HTTP cache store, held for this answer, is the caller's
/// to drop (cache/transaction.zig).
///
/// STATED DEVIATION ([ruling orb1-12], docs/deviations.md): step 4.4.2.1
/// takes every request whose destination is the empty string, not fetch()'s
/// alone - a `<link rel=prefetch>`'s too. Chrome handles a blocked response
/// of a destination-"" request so (orb_impl.cc ShouldHandleBlockedResponseAs:
/// kEmptyResponse, still aborting the load), Firefox loads a prefetch out of
/// ORB's reach; both fire a cross-origin prefetch's load event
/// (preload/prefetch-events.html), where a network error would fire error.
pub fn safelistBlocked(allocator: Allocator, params: *FetchParams, response: *InternalResponse) HttpFetchError!HttpFetchNext {
    const fetch_initiated = if (params.request.initiator_type) |t| t == .fetch else false;
    if (fetch_initiated or params.request.destination == .empty) {
        dropBody(response);
        return safelistChecked(allocator, params, response);
    }
    response.deinit();
    return .{ .response = internal_response.networkErrorWith(allocator, .blocked_by_orb) catch return HttpFetchError.OutOfMemory };
}

/// "Set response's body to null and disregard any enqueuing toward it": its
/// pipe goes, and with no reader left the transfer stops.
fn dropBody(response: *InternalResponse) void {
    if (response.body) |body| body.deinit();
    response.body = null;
}

/// HTTP fetch steps 4.5-6 for `response` (taken), once step 4.4 let it
/// through.
fn safelistChecked(allocator: Allocator, params: *FetchParams, response: *InternalResponse) HttpFetchError!HttpFetchNext {
    const request = params.request;
    const final_response = response;

    // Step 4.5: If request's response tainting is "cors" and a CORS check
    // for request and response returns failure, then return a network
    // error. Here, not in HTTP-network fetch, because it covers a 304 the
    // cache revalidated too - and before step 8's redirect handling, since a
    // redirect is checked like any response.
    if (request.response_tainting == .cors and !isNetworkError(final_response)) {
        const cors_result = corsCheck(allocator, request, final_response) catch return HttpFetchError.OutOfMemory;
        if (cors_result == .failure) {
            final_response.deinit();
            return HttpFetchError.CorsError;
        }
    }

    // Step 4.6: If the TAO check for request and response returns failure,
    // then set request's timing allow failed flag - every response of a
    // redirect chain is checked, and one failure fails the rest.
    if (!isNetworkError(final_response) and !taoCheckPasses(request, final_response)) {
        request.timing_allow_failed = true;
    }

    // Step 5: the cross-origin resource policy check, for an opaque
    // response.
    if (try corpBlocks(allocator, request, final_response)) {
        final_response.deinit();
        return .{ .response = try internal_response.networkError(allocator) };
    }

    return redirectSteps(allocator, params, final_response);
}

/// HTTP fetch step 5: "If either request's response tainting or response's
/// type is "opaque", and the cross-origin resource policy check with
/// request's origin, request's client, request's destination, and
/// internalResponse returns blocked, then return a network error." It runs
/// for the network's responses and a service worker's alike: the request's
/// client and the worker can have different embedder policies. The client's
/// embedder policy is its policy container's, which the request carries a
/// clone of (populate request from client step 3); a request no client
/// populated has none to apply (a new embedder policy), and one whose origin
/// is still "client" was made by the user agent for itself and is not
/// checked. Steps 4 and 6's reports go to the request's client through its
/// coep_violation_reporter (dom.coep_reporting), when it has one.
fn corpBlocks(allocator: Allocator, request: *InternalRequest, response: *InternalResponse) HttpFetchError!bool {
    if (isNetworkError(response)) return false;
    if (request.response_tainting != .@"opaque" and response.response_type != .@"opaque") return false;
    const origin: []const u8 = switch (request.origin) {
        .client => return false,
        .origin => |o| o,
    };
    const no_policy: cross_origin_policies.EmbedderPolicy = .{};
    const embedder_policy: *const cross_origin_policies.EmbedderPolicy = switch (request.policy_container) {
        .client => &no_policy,
        .container => |*container| container.embedderPolicy(),
    };
    const corp = response.header_list.get(allocator, "Cross-Origin-Resource-Policy") catch return HttpFetchError.OutOfMemory;
    defer if (corp) |value| allocator.free(value);
    const check = cross_origin_policies.corpCheck(allocator, origin, embedder_policy, .{
        .url = response.url() orelse request.currentUrl(),
        .corp = corp,
        .request_includes_credentials = response.request_includes_credentials,
    }, false) catch return HttpFetchError.OutOfMemory;
    if (request.coep_violation_reporter) |reporter| {
        // "Queue a cross-origin embedder policy CORP violation report" step 2:
        // "serializing a response URL for reporting with response" reads its
        // URL list[0] - which main fetch makes request's URL list, so the
        // URL the request started at, not where its redirects ended
        // (reporting-subresource-corp.https.html's redirect case). The
        // stripping is dom.coep_reporting's.
        const blocked_url = request.getUrl();
        // 4. The report-only value's check blocked: a "reporting" report.
        if (check.report_only_blocks) reporter.report(reporter.context, &.{
            .blocked_url = blocked_url,
            .destination = request.destination,
            .report_only = true,
            .endpoint = embedder_policy.report_only_reporting_endpoint,
        });
        // 6. The embedder policy's value blocked: an "enforce" report.
        if (check.enforced_by_embedder_policy) reporter.report(reporter.context, &.{
            .blocked_url = blocked_url,
            .destination = request.destination,
            .report_only = false,
            .endpoint = embedder_policy.reporting_endpoint,
        });
    }
    if (check.result == .blocked) request.refuse(if (check.enforced_by_embedder_policy) .corp_for_embedder else if (std.mem.eql(u8, corp orelse "", "same-site")) .corp_same_site else .corp_same_origin, "");
    return check.result == .blocked;
}

/// HTTP fetch step 6, for `response` (taken) - the network's, or a service
/// worker's: a redirect status is handled by the request's redirect mode.
fn redirectSteps(allocator: Allocator, params: *FetchParams, response: *InternalResponse) HttpFetchError!HttpFetchNext {
    const request = params.request;
    const final_response = response;
    // Step 6: If response's status is a redirect status, handle based on redirect mode
    // Per WHATWG Fetch spec: check redirect status AFTER getting response
    if (!isNetworkError(final_response) and internal_response.isRedirectStatus(final_response.status)) {
        switch (request.redirect_mode) {
            .@"error" => {
                // Return a network error
                final_response.deinit();
                return .{ .response = try internal_response.networkError(allocator) };
            },
            .manual => {
                // 1. A navigate request: the controller's next manual
                // redirect steps run HTTP-redirect fetch given fetchParams
                // and response - HTML "create navigation params by fetching"
                // step 21.6 asks for them, hop by hop, so every hop's main
                // fetch reaches HTTP fetch step 3 (a service worker) again.
                // The response is handed over as it is.
                if (request.mode == .navigate) return .{ .manual_redirect = final_response };
                // 2. Otherwise an opaque-redirect filtered response: Crane
                // marks the filter on the response itself.
                final_response.response_type = .opaqueredirect;
                return .{ .response = final_response };
            },
            .follow => {
                // Step 6.2 "follow": on with HTTP-redirect fetch. The
                // response in hand IS the redirect - it is not fetched again.
                return httpRedirectFetchStart(allocator, params, final_response);
            },
        }
    }

    return .{ .response = final_response };
}

/// HTTP fetch step 3, handed to a service worker: the call its answer comes
/// on, and step 3.3's serviceWorkerStartTime.
pub const ServiceWorkerStep = struct {
    call: *service_worker_fetch.Call,
    start_time: f64,
    /// Handle Fetch 13.3.4: the network races the fetch event
    /// (`Route.Start.race`) - the event loop's driver fetches the request
    /// beside it.
    race: bool = false,
};

/// HTTP fetch step 3: "If request's service-workers mode is "all"", hand it
/// to Service Workers' Handle Fetch through its route (`InternalRequest.
/// service_worker`). Null when it has no route - no service worker can see
/// it - or Handle Fetch returned null: step 4, the network, is next. Steps
/// 3.1-3.2's requestForServiceWorker (a clone, its body copied) is what the
/// route's owner makes of the request for the service worker's thread.
pub fn handleFetchStart(params: *FetchParams) HttpFetchError!?ServiceWorkerStep {
    const request = params.request;
    if (request.service_workers_mode != .all) return null;
    // Stated, golden rule 2 (ruling swtiming1-2): the fetch timing info's
    // service worker items are this hop's. The spec sets them at 3.5.2-3.5.3
    // (and 3.6) and never clears them, so a navigation's redirect - every hop
    // of which reaches this step, its redirect mode "manual" - would report
    // an earlier hop's worker for a final request no worker saw. Chrome
    // starts each redirect's load timing afresh (NavigationURLLoaderImpl::
    // FollowRedirect resets head_update_params_) and WebKit too
    // (NetworkResourceLoader::continueWillSendRequest resets its
    // ServiceWorkerTimingInfo and workerStart for a navigation's redirect);
    // w3c/resource-timing#119: workerStart is "about the worker that handled
    // the final request after redirects". A hop that does not come here - a
    // subresource's after the network's redirect, "none" since step 4.2 -
    // keeps the worker that fell back on its first hop, as both browsers do.
    params.timing_info.final_service_worker_start_time = 0;
    params.timing_info.service_worker_timing_info = null;
    const route = request.service_worker orelse return null;
    // 3.3. serviceWorkerStartTime: the coarsened shared current time (the
    // fetch timing info's clock; Resource Timing coarsens on conversion).
    const start_time = getCurrentTimeMs();
    // 3.4. fetchResponse: the result of Handle Fetch.
    const started = route.handle(route.context, request, route.client) catch return HttpFetchError.OutOfMemory;
    return switch (started) {
        .network => null,
        .call => |call| .{ .call = call, .start_time = start_time },
        .race => |call| .{ .call = call, .start_time = start_time, .race = true },
    };
}

/// HTTP fetch step 3.6: Handle Fetch returned a service worker timing info,
/// `timing` - here the fetch event's, its worker having fallen back to the
/// network (service_worker_fetch.Call.Answer.timing_info) - and step 4, the
/// network, is next. `start_time` is step 3.3's serviceWorkerStartTime.
pub fn serviceWorkerFallback(params: *FetchParams, timing: @import("../internal/fetch_timing.zig").ServiceWorkerTimingInfo, start_time: f64) void {
    // 3.6. The fetch timing info's service worker timing info: Navigation
    // Timing's workerStart and fetchStart read it.
    params.timing_info.service_worker_timing_info = timing;
    // Stated (ruling swtiming1-1): 3.5.2's final service worker start time
    // too, which the spec sets only for a response - Resource Timing's
    // workerStart reads it, and Chrome (ServiceWorkerSubresourceLoader's
    // RewriteResponseHead: service_worker_start_time) and WebKit
    // (NetworkResourceLoader keeps workerStart through
    // serviceWorkerDidNotHandle) keep it for a subresource the worker let go.
    params.timing_info.final_service_worker_start_time = start_time;
}

/// HTTP fetch step 3.5, for the response (taken) a service worker answered
/// with, then step 6 (its redirect status, by the request's redirect mode:
/// a redirect followed runs main fetch again - and, the service-workers
/// mode still "all", the service worker again). Step 5's cross-origin
/// resource policy check is not done here, as it is not for the network's
/// responses either (HTTP fetch has none yet).
pub fn serviceWorkerResponse(allocator: Allocator, params: *FetchParams, response: *InternalResponse, start_time: f64) HttpFetchError!HttpFetchNext {
    const request = params.request;
    // The moment this step received fetchResponse.
    const received = getCurrentTimeMs();
    // 3.5.2. The fetch timing info's final service worker start time.
    params.timing_info.final_service_worker_start_time = start_time;
    // 3.5.3. The fetch timing info's service worker timing info: the
    // response's (Create Fetch Event and Dispatch step 18 set it).
    params.timing_info.service_worker_timing_info = response.service_worker_timing_info;
    // Stated, golden rule 2 (ruling swtiming1-3): the final network-request
    // and network-response start times, which only HTTP-network fetch sets,
    // so the spec leaves requestStart and responseStart 0 - below fetchStart
    // - for a worker's response. The browsers split three ways:
    // - Chrome: requestStart is the fetch event's dispatch time
    //   (ServiceWorkerMainResourceLoader / ServiceWorkerSubresourceLoader:
    //   send_start = dispatch_event_time, "Exposed as
    //   PerformanceResourceTiming#requestStart"), responseStart the moment
    //   the worker's response reached the loader (receive_headers_start in
    //   StartResponse).
    // - Firefox: requestStart is the fetch event's handling
    //   (PerformanceTimingData::RequestStartHighRes falls back to
    //   mWorkerRequestStart, HandleFetchEventStart), and responseStart falls
    //   back to requestStart (ResponseStartHighRes).
    // - Safari: the Response object's own network load metrics
    //   (ServiceWorkerFetch: didFinish(response->networkLoadMetrics())) -
    //   the inner fetch's for respondWith(fetch()), none for a constructed
    //   Response, whose responseStart is then 0 (wpt.fyi 8becd6459e,
    //   resource-timing.sub.https.html "Generated response ... got 0").
    // requestStart = the dispatch time has a majority (Chrome and Firefox),
    // and so has a non-zero responseStart (Chrome and Firefox; Safari too
    // for respondWith(fetch())). Chrome's arrival moment for responseStart
    // completes one shipping browser's behaviour and is the meaning
    // w3c/resource-timing#119 states ("responseStart means when the
    // respondWith() promise resolves"), the one service-workers/
    // service-worker/resource-timing-fetch-variants.https.html's delay
    // subtests check (Chrome PASS; Firefox, Safari FAIL), and the same rule
    // Crane follows for an HTTP cache hit (the moment the cache answered,
    // httpNetworkOrCacheFetch below). A response with no dispatch time (a
    // raced network response, Handle Fetch 13.3.4) has its arrival for both.
    const dispatched = if (response.service_worker_timing_info) |sw| sw.fetch_event_dispatch_time else 0;
    params.timing_info.final_network_request_start_time = if (dispatched != 0) dispatched else received;
    params.timing_info.final_network_response_start_time = received;
    // Stated: the client made no connection, so its final connection
    // timing info is a reused connection's at its fetch start, with no TLS
    // time - Chrome, Firefox and Safari all report connectStart ==
    // fetchStart for a service worker's response (resource-timing-fetch-
    // variants.https.html "Connection info...", wpt.fyi df642c4142); Blink's
    // PerformanceResourceTiming::connectStart returns fetchStart when no
    // network request was made. The spec leaves it null.
    params.timing_info.final_connection_timing_info = @import("../internal/fetch_timing.zig").ConnectionTimingInfo.noConnection(params.timing_info.post_redirect_start_time);
    // 3.5.4. A request body goes no further: a byte body is borrowed and
    // needs no cancel; a stream body was never handed to the service worker
    // (its route sends such a request to the network).
    // 3.5.5. internalResponse: the response itself - Crane marks the filter
    // on the response and applies it where script reads it.
    // 3.5.7. The response may not be used for this request: a network error.
    const kind = response.response_type;
    // The URL list as the filtered response has it: an opaque one's is
    // empty (its internal response's, which the response carries here, is
    // the network's).
    const url_count = if (kind == .@"opaque") 0 else response.url_list.items.len;
    if (kind == .@"error" or
        (request.mode == .same_origin and kind == .cors) or
        (request.mode != .no_cors and kind == .@"opaque") or
        (request.redirect_mode != .manual and kind == .opaqueredirect) or
        (request.redirect_mode != .follow and url_count > 1))
    {
        response.deinit();
        return .{ .response = try internal_response.networkError(allocator) };
    }
    // The client's timing allow check for the worker's response. Stated:
    // the spec runs no TAO check on it (step 4.5 is the network's), so main
    // fetch step 19 would pass any service worker response; Chrome and
    // Firefox hide a filtered one's timing unless it passed
    // (resource-timing-cross-origin-server-timing.https.html cases 1-6,
    // wpt.fyi df642c4142; Safari fails case 1).
    if (!serviceWorkerResponseTimingAllowed(request, response)) request.timing_allow_failed = true;
    // An opaque-redirect response is what step 6's "manual" makes: it is
    // handed on as it is - but for a navigation, whose step 6 reads its
    // internal response's redirect status (3.5.5's internalResponse, which a
    // service worker's opaque-redirect carries: fetch_event.potentialResponse)
    // and sets the next manual redirect steps (a worker's
    // respondWith(fetch(event.request)) of a navigation's redirect hop).
    if (kind == .opaqueredirect and request.mode != .navigate) return .{ .response = response };
    // Step 5, for the service worker's response (corpBlocks).
    if (try corpBlocks(allocator, request, response)) {
        response.deinit();
        return .{ .response = try internal_response.networkError(allocator) };
    }
    return redirectSteps(allocator, params, response);
}

/// Whether a service worker's `response` keeps the client `request`'s
/// timing allowed - Chromium's ServiceWorkerSubresourceLoader: a synthetic
/// ("default") or basic response is the client's own origin's, and passes;
/// a filtered one (CORS, opaque) wraps a cross-origin response and passes
/// only when the worker's fetch of it passed the TAO check (its timing
/// allow passed flag) AND its `Timing-Allow-Origin` passes for the client's
/// origin - `*` or the request origin, serialized. Anything else (an
/// opaque-redirect) does not pass. A navigation's request has a rule of its
/// own (`navigationServiceWorkerResponseTimingAllowed`).
fn serviceWorkerResponseTimingAllowed(request: *const InternalRequest, response: *const InternalResponse) bool {
    if (request.mode == .navigate) return navigationServiceWorkerResponseTimingAllowed(request, response);
    return switch (response.response_type) {
        .default, .basic => true,
        .cors, .@"opaque" => response.timing_allow_passed and timingAllowOriginNames(request, response),
        .@"error", .opaqueredirect => false,
    };
}

/// `serviceWorkerResponseTimingAllowed` for a navigation's request, whose
/// origin is its initiator's - for a nested navigable's navigation, the
/// container document's. Stated, golden rule 2 (ruling swtiming1-5): the
/// spec runs no TAO check on a worker's response, so a cross-origin iframe
/// answered by its own origin's worker would hand the container its full
/// timing, workerStart among it. Chrome, Firefox and Safari all keep it from
/// a container the response does not name
/// (resource-timing/workerStart-tao-protected.https.html "must not expose
/// workerStart when there is a TAO failure": PASS in all three, wpt.fyi
/// 8becd6459e). The rule is Chromium's ServiceWorkerMainResourceLoader::
/// StartResponse: the response passed its own check, AND either it is a
/// basic or synthetic response to a request whose initiator is same origin
/// with its URL, or its `Timing-Allow-Origin` names the initiator. Gecko
/// checks every resource channel - intercepted or not - against the loading
/// document's principal the same way (CacheablePerformanceTimingData::
/// CheckTimingAllowedForOrigin: TimingAllowCheck(loadingPrincipal)). A
/// constructed Response ran no check of its own: it counts as passed, as
/// Blink's FetchResponseData starts (timing_allow_passed_(true)) where
/// Crane's InternalResponse starts unset.
fn navigationServiceWorkerResponseTimingAllowed(request: *const InternalRequest, response: *const InternalResponse) bool {
    const passed = response.response_type == .default or response.timing_allow_passed;
    if (!passed) return false;
    return switch (response.response_type) {
        // Out of memory comparing the origins: not allowed (the safe answer).
        .default, .basic => (request.currentUrlIsSameOrigin() catch false) or timingAllowOriginNames(request, response),
        .cors, .@"opaque" => timingAllowOriginNames(request, response),
        .@"error", .opaqueredirect => false,
    };
}

/// TAO check steps 3-5 alone: `response`'s `Timing-Allow-Origin` values
/// hold `*` or `request`'s origin, serialized.
fn timingAllowOriginNames(request: *const InternalRequest, response: *const InternalResponse) bool {
    if (response.header_list.getFirstValue("Timing-Allow-Origin") == null) return false;
    const serialized = request.serializeOrigin(request.allocator) catch return false;
    defer request.allocator.free(serialized);
    for (response.header_list.entries.items) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, "Timing-Allow-Origin")) continue;
        var values = std.mem.splitScalar(u8, header.value, ',');
        while (values.next()) |raw| {
            const value = std.mem.trim(u8, raw, " \t");
            if (std.mem.eql(u8, value, "*") or std.mem.eql(u8, value, serialized)) return true;
        }
    }
    return false;
}

/// Fetch 4.11 "TAO check" for `request` and `response`.
///
/// Spec: https://fetch.spec.whatwg.org/#concept-tao-check
fn taoCheckPasses(request: *const InternalRequest, response: *const InternalResponse) bool {
    // 1. request's origin is not "client" here (main fetch resolved it; a
    //    request that never had one serializes as "null").
    // 2. If request's timing allow failed flag is set, then return failure.
    if (request.timing_allow_failed) return false;
    // 3-4. `Timing-Allow-Origin`, gotten, decoded and split: `*` succeeds
    // without serializing an origin.
    if (response.header_list.getFirstValue("Timing-Allow-Origin") != null) {
        for (response.header_list.entries.items) |header| {
            if (!std.ascii.eqlIgnoreCase(header.name, "Timing-Allow-Origin")) continue;
            var values = std.mem.splitScalar(u8, header.value, ',');
            while (values.next()) |raw| {
                const value = std.mem.trim(u8, raw, " \t");
                if (std.mem.eql(u8, value, "*")) return true;
            }
        }
        // 5. Serialize the REQUEST origin: a redirect-tainted chain yields
        // "null", even when the stored original origin is a tuple origin.
        const serialized = request.serializeOrigin(request.allocator) catch return false;
        defer request.allocator.free(serialized);
        for (response.header_list.entries.items) |header| {
            if (!std.ascii.eqlIgnoreCase(header.name, "Timing-Allow-Origin")) continue;
            var values = std.mem.splitScalar(u8, header.value, ',');
            while (values.next()) |raw| {
                if (std.mem.eql(u8, std.mem.trim(u8, raw, " \t"), serialized)) return true;
            }
        }
    }
    // 6. A navigation of a nested navigable to another origin than its
    //    request's ORIGINAL origin: failure (not the serialization above).
    //    Stated: a navigation whose redirect-taint is not "same-origin"
    //    (SO -> XO -> SO) fails too, whatever its current URL - Chromium's
    //    CorsURLLoader::PassesTimingAllowOriginCheck fails a navigate-mode
    //    request that is `tainted_`, and Chrome, Firefox and Safari all mask
    //    SO-XO-SO-redirect-chain-tao.https.html's partial-TAO iframe (wpt.fyi
    //    df642c4142), where the spec's step 6 alone passes its last hop.
    const origin: []const u8 = switch (request.origin) {
        .origin => |o| o,
        .client => "null",
    };
    if (request.mode == .navigate) {
        if (!sameHttpOrigin(request.currentUrl(), origin)) return false;
        if (!(request.redirectTaintIsSameOrigin() catch false)) return false;
    }
    // 7. If request's response tainting is "basic", then return success.
    // 8. Return failure.
    return request.response_tainting == .basic;
}

/// HTTP-redirect fetch, up to its recursive main fetch: steps 1-19.
///
/// Spec: https://fetch.spec.whatwg.org/#http-redirect-fetch
///
/// Takes ownership of `response`, the redirect being followed. The previous
/// version took no response at all: it fetched the redirecting URL a SECOND
/// time, appended the raw `Location` value to the URL list without parsing it,
/// and then read `response.status` after `response.deinit()` - a use-after-free
/// that crashed `fetch/api/redirect/redirect-{location,mode,to-dataurl}.any.js`
/// and `fetch/api/cors/cors-redirect.any.js`.
///
/// `.response` is what HTTP-redirect fetch returns without fetching again;
/// `.recursive_main_fetch` means steps 20-22 are next.
pub fn httpRedirectFetchStart(
    allocator: Allocator,
    params: *FetchParams,
    response: *InternalResponse,
) HttpFetchError!HttpFetchNext {
    // Step 1: Let request be fetchParams's request.
    const request = params.request;

    // Step 2: Let internalResponse be response. Nothing at this layer is a
    // filtered response yet.

    // Step 3: Let locationURL be internalResponse's location URL given
    // request's current URL's fragment.
    const location = locationUrl(allocator, response, request.currentUrl()) catch |err| {
        response.deinit();
        return switch (err) {
            error.OutOfMemory => HttpFetchError.OutOfMemory,
            // Step 5: If locationURL is failure, return a network error.
            error.InvalidLocation => .{ .response = try internal_response.networkError(allocator) },
        };
    };

    // Step 4: If locationURL is null, then return response.
    const location_url = location orelse return .{ .response = response };
    defer allocator.free(location_url);

    // Everything below needs only the status and step 19's policy, so read
    // them before letting the redirect response go.
    const status = response.status;
    const redirect_policy = referrerPolicyOf(allocator, response) catch {
        response.deinit();
        return HttpFetchError.OutOfMemory;
    };
    response.deinit();

    // Step 6: If locationURL's scheme is not an HTTP(S) scheme, return a
    // network error.
    // (Where a client answers for a file, it may name another one: Chrome 160.)
    const is_other_file = request.is_held_file and std.mem.startsWith(u8, location_url, "file:");
    if (!is_other_file and !std.mem.startsWith(u8, location_url, "http:") and !std.mem.startsWith(u8, location_url, "https:")) {
        return .{ .response = try internal_response.networkError(allocator) };
    }

    // Step 7: If request's redirect count is 20, return a network error
    // (Chromium's ERR_TOO_MANY_REDIRECTS).
    if (request.redirect_count >= 20) {
        return .{ .response = try internal_response.networkErrorWith(allocator, .too_many_redirects) };
    }

    // Step 8: Increase request's redirect count by 1.
    request.redirect_count += 1;

    // Steps 9-10: a CORS request is not redirected to a URL with
    // credentials - unless, in cors mode, to its own origin while its
    // tainting is not yet "cors".
    if (request.mode == .cors or request.response_tainting == .cors) {
        const has_credentials = urlIncludesCredentials(allocator, location_url) catch return HttpFetchError.OutOfMemory;
        if (has_credentials) {
            // 9. If request's mode is "cors", locationURL includes
            //    credentials, and request's origin is not same origin with
            //    locationURL's origin, then return a network error.
            const same = switch (request.origin) {
                .client => true,
                .origin => |o| origins.sameOrigin(allocator, location_url, o) catch return HttpFetchError.OutOfMemory,
            };
            // 10. If request's response tainting is "cors" and locationURL
            //     includes credentials, then return a network error.
            if ((request.mode == .cors and !same) or request.response_tainting == .cors) {
                const told = @import("csp").violation_events.stripUrlForReports(allocator, location_url) catch return HttpFetchError.OutOfMemory;
                defer allocator.free(told);
                request.refuse(.cors_redirect_credentials, told);
                return .{ .response = try internal_response.networkError(allocator) };
            }
        }
    }

    // Step 11: If internalResponse's status is not 303, request's body is
    // non-null, and request's body's source is null, return a network error.
    // A byte body always has a source; only a stream body can lack one.
    if (status != 303) {
        if (request.body) |b| switch (b) {
            .bytes => {},
            .body => |body| if (body.source == .none) {
                return .{ .response = try internal_response.networkError(allocator) };
            },
        };
    }

    // Step 12: POST under 301/302, or anything but GET/HEAD under 303, becomes
    // a GET without a body or its body headers.
    if (redirectBecomesGet(status, request.method)) {
        // Step 12.1
        request.setMethod("GET") catch return HttpFetchError.OutOfMemory;
        if (request.body) |b| switch (b) {
            .body => |body| body.deinit(),
            .bytes => {}, // borrowed, never owned by the request
        };
        request.body = null;

        // Step 12.2: delete each request-body-header name.
        request.loseBodyHeaders() catch return HttpFetchError.OutOfMemory;
    }

    // Step 13: crossing to another origin drops `Authorization`, the one CORS
    // non-wildcard request-header name.
    if (!sameHttpOrigin(request.currentUrl(), location_url)) {
        request.header_list.delete("Authorization");
    }

    // Step 14: re-extracting a byte body from its source yields the same
    // bytes, so there is nothing to do for the bodies this layer carries.

    // Steps 15-17: timing info.
    const now = getCurrentTimeMs();
    params.timing_info.redirect_end_time = now;
    params.timing_info.post_redirect_start_time = now;
    if (params.timing_info.redirect_start_time == 0) {
        params.timing_info.redirect_start_time = params.timing_info.start_time;
    }

    // Step 18: Append locationURL to request's URL list.
    request.addUrl(location_url) catch return HttpFetchError.OutOfMemory;

    // Step 19: set request's referrer policy on redirect: "If policy is not
    // the empty string, then set request's referrer policy to policy."
    if (redirect_policy) |policy| request.referrer_policy = policy;

    // Steps 20-22: recursive main fetch. Redirect mode "manual" only reaches
    // here for a navigation, which this layer does not do, so recursive stays
    // true.
    return .recursive_main_fetch;
}

/// HTTP-redirect fetch after its recursive main fetch returned `response`,
/// whose ownership passes in. Returns what HTTP-redirect fetch returns.
pub fn httpRedirectFetchFinish(params: *FetchParams, response: *InternalResponse) HttpFetchError!*InternalResponse {
    const request = params.request;

    // A response's URL list is the request's: it is what makes `redirected`
    // true and `url` the final URL. Network errors keep theirs empty.
    if (response.response_type != .@"error") {
        response.clearUrls();
        for (request.url_list.items) |u| {
            response.addUrl(u) catch {
                response.deinit();
                return HttpFetchError.OutOfMemory;
            };
        }
    }

    return response;
}

/// Referrer Policy "parse a referrer policy from a Referrer-Policy header"
/// on `response`: the last of its `Referrer-Policy` values that is a
/// referrer policy, or null for the empty string (none is).
fn referrerPolicyOf(allocator: Allocator, response: *InternalResponse) !?internal_request.ReferrerPolicy {
    const value = (try response.header_list.get(allocator, "Referrer-Policy")) orelse return null;
    defer allocator.free(value);
    const parsed = referrer_policy.parseReferrerPolicyHeader(value) orelse return null;
    return std.meta.stringToEnum(internal_request.ReferrerPolicy, @tagName(parsed));
}

/// URL "includes credentials": a non-empty username or password.
fn urlIncludesCredentials(allocator: Allocator, url: []const u8) !bool {
    var record = basic_parser.parse(allocator, url, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return false,
    };
    defer record.deinit();
    return record.username().len > 0 or record.password().len > 0;
}

/// HTTP-redirect fetch step 12: does following this redirect turn the request
/// into a GET?
fn redirectBecomesGet(status: u16, method: []const u8) bool {
    if ((status == 301 or status == 302) and std.mem.eql(u8, method, "POST")) return true;
    if (status == 303 and !std.mem.eql(u8, method, "GET") and !std.mem.eql(u8, method, "HEAD")) return true;
    return false;
}

/// Are two SERIALIZED HTTP(S) URLs same origin?
///
/// Spec: https://html.spec.whatwg.org/multipage/browsers.html#same-origin - the
/// tuple (scheme, host, port). Comparing text is exact here because both sides
/// come out of the same serializer: scheme and host are canonical, a default
/// port is already elided, and userinfo - the only thing between `//` and the
/// host - ends at the one `@` the serializer leaves unescaped.
fn sameHttpOrigin(a: []const u8, b: []const u8) bool {
    const pa = splitOrigin(a) orelse return false;
    const pb = splitOrigin(b) orelse return false;
    return std.mem.eql(u8, pa.scheme, pb.scheme) and std.mem.eql(u8, pa.host_port, pb.host_port);
}

const OriginParts = struct { scheme: []const u8, host_port: []const u8 };

fn splitOrigin(serialized: []const u8) ?OriginParts {
    const sep = std.mem.indexOf(u8, serialized, "://") orelse return null;
    const rest = serialized[sep + 3 ..];
    const authority = rest[0 .. std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len];
    const host_start = if (std.mem.lastIndexOfScalar(u8, authority, '@')) |at| at + 1 else 0;
    return .{ .scheme = serialized[0..sep], .host_port = authority[host_start..] };
}

pub const LocationError = error{ OutOfMemory, InvalidLocation };

/// A response's location URL.
///
/// Spec: https://fetch.spec.whatwg.org/#concept-response-location-url
///
/// Returns null when there is no `Location` header, an owned serialized URL
/// otherwise, and `error.InvalidLocation` for the spec's "failure": more than
/// one `Location` value, or one that does not parse against the response's URL
/// (`request_url`, the request's current one, for a response with none).
pub fn locationUrl(allocator: Allocator, response: *InternalResponse, request_url: []const u8) LocationError!?[]u8 {
    // Step 1: If response's status is not a redirect status, return null.
    if (!internal_response.isRedirectStatus(response.status)) return null;

    // Step 2: Let location be the result of extracting header list values
    // given `Location` and response's header list. `Location` is a
    // single-value header, so two of them are failure.
    var value: ?[]const u8 = null;
    for (response.header_list.iterator()) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, "Location")) continue;
        if (value != null) return error.InvalidLocation;
        value = header.value;
    }
    const raw = value orelse return null;

    // Step 3: parse location with response's URL. The response that a service
    // worker's script makes has none, and by the letter an address that is not
    // whole fails there. It is taken below the request's current URL, as the
    // script means it and as Chrome 160, Firefox 162 and Safari 27.3 do
    // ([ruling cmds1-46], GitHub #1748; docs/deviations.md).
    var base_record: ?url_record.URLRecord = basic_parser.parse(allocator, response.url() orelse request_url, null) catch null;
    defer if (base_record) |*b| b.deinit();

    var parsed = basic_parser.parse(
        allocator,
        std.mem.trim(u8, raw, " \t"),
        if (base_record) |*b| b else null,
    ) catch return error.InvalidLocation;
    defer parsed.deinit();

    const serialized = url_serializer.serialize(allocator, &parsed, false) catch return error.OutOfMemory;

    // Step 4: If location is a URL whose fragment is null, set location's
    // fragment to requestFragment - the request's current URL's fragment.
    // Appending `#fragment` to the serialization is the same URL.
    if (parsed.fragment() == null) {
        if (std.mem.indexOfScalar(u8, request_url, '#')) |hash| {
            defer allocator.free(serialized);
            return std.mem.concat(allocator, u8, &.{ serialized, request_url[hash..] }) catch error.OutOfMemory;
        }
    }

    // Step 5: Return location.
    return @constCast(serialized);
}

/// Where HTTP-network-or-cache fetch's steps before the network leave it.
pub const HttpNetworkStart = union(enum) {
    /// Its response is already decided, with no request sent - a stored
    /// response (step 26.2.2.3), or a network error.
    response: *InternalResponse,
    /// HTTP-network fetch has built this request; it is the network's to
    /// answer.
    network: Network,
    /// Step 26.1, collapsed (RFC 9111 4; fetch/cache/transaction.zig): the
    /// HTTP cache has no response to answer with, but another fetch's
    /// response for the key is on its way. Run this again once the record
    /// settled (or its bounds passed). OWNED: one reference to the record.
    wait: *http_cache.InFlight,

    pub const Network = struct {
        /// Its header list is owned - `freeNetworkRequest` releases it - and
        /// is httpRequest's as sent, which the cache's Vary data is taken
        /// from.
        request: NetworkRequest,
        /// The cache's part of the fetch (steps 11.3-11.5), for after the
        /// network's answer: `cache.Transaction.afterNetwork`. OWNED
        /// (`deinit`).
        cache: ?http_cache.Transaction = null,
        /// The stored response that answers the request once whoever holds
        /// it has let it go as it is (`HttpFetchOptions.may_be_held`):
        /// `cache` is null then. OWNED.
        stored: ?*InternalResponse = null,
    };
};

/// HTTP-network-or-cache fetch, up to the request HTTP-network fetch sends:
/// steps 8.1-8.26 - httpRequest's headers, then the HTTP cache (24-26,
/// fetch/cache/transaction.zig) - and 11.1, or the response the cache gives.
///
/// Spec: https://fetch.spec.whatwg.org/#http-network-or-cache-fetch
pub fn httpNetworkOrCacheFetchStart(
    allocator: Allocator,
    params: *FetchParams,
    options: HttpFetchOptions,
) HttpFetchError!HttpNetworkStart {
    const request = params.request;

    // HTTP-network fetch, step 8.3: "If connection is an HTTP/1.x
    // connection, request's body is non-null, and request's body's source is
    // null, then return a network error." A body with no source was made
    // from a ReadableStream, and cannot be sent twice; only HTTP/2 and later
    // send one. A cleartext connection is always HTTP/1.x here (there is no
    // h2c), so an http: URL's is refused now; an https: one's connection is
    // HTTP/2 only if ALPN chooses h2, which the network layer checks before
    // sending anything (NetworkRequest.require_http2).
    var require_http2 = false;
    if (request.body) |b| switch (b) {
        .bytes => {},
        .body => |body| if (body.source == .none) {
            if (!std.ascii.startsWithIgnoreCase(request.currentUrl(), "https:")) return .{ .response = try internal_response.networkError(allocator) };
            require_http2 = true;
        },
    };

    // Steps 8.7-8.19 add headers to httpRequest - here, to the request
    // sent, not to request itself: httpRequest is its clone, and a redirect's
    // main fetch adds its own.
    var added: std.ArrayListUnmanaged(NetworkRequest.Header) = .empty;
    defer added.deinit(allocator);
    errdefer for (added.items) |header| allocator.free(header.value);
    httpRequestHeaders(allocator, request, &added) catch return HttpFetchError.OutOfMemory;
    try appendAuthorization(allocator, request, options.is_authentication_fetch, options.prompted, &added);
    // 8.22, a proxy-authentication entry (step 16.4's), is the driver's to add once it
    // is known by which proxy the request goes (FetchJob.giveProxyPassword).

    // 24-26: the HTTP cache partition, and in it a stored response - the
    // response, or the validators the request carries to the network.
    const begun: http_cache.Transaction.Begin = if (request.is_held_file) .bypass else try http_cache.Transaction.beginWith(allocator, request, .{
        .author = request.header_list.iterator(),
        .added = added.items,
    }, http_cache.clockNow(), .{ .may_wait = options.may_wait_for_cache });
    var validators: struct { etag: ?[]const u8 = null, date: ?[]const u8 = null } = .{};
    var kept: ?*InternalResponse = null;
    errdefer if (kept) |stored| stored.deinit();
    var transaction: ?http_cache.Transaction = switch (begun) {
        .bypass => null,
        .response => |stored| answered: {
            // Local Network Access 3.1.1's step for a stored response: "Let
            // localNetworkAccessCheckResult be the result of running Local
            // Network Access check for request and response's IP address", or
            // a page would learn what was fetched from somebody's router.
            const reach = reachOf(request) catch |err| {
                stored.deinit();
                return err;
            };
            if (!reach.has(stored.address_space orelse .public)) {
                stored.deinit();
                const failed = try internal_response.networkErrorWith(allocator, .blocked_by_local_network_access_checks);
                for (added.items) |header| allocator.free(header.value);
                return .{ .response = failed };
            }
            if (options.may_be_held) {
                kept = stored;
                break :answered null;
            }
            // 26.2.2.3: no request is sent.
            for (added.items) |header| allocator.free(header.value);
            // Stated: no connection was made, so the final connection timing
            // info is one at the fetch's post-redirect start with no TLS
            // time, as Chrome, Firefox and Safari report a cache hit (Fetch
            // leaves it null; ConnectionTimingInfo.noConnection says why).
            // Before, it stayed null and Resource Timing read 0, below
            // fetchStart (resource-timing-level1.sub.html, which checks every
            // entry - the harness among them, once it was fetched as in a
            // browser; lane wptcfg).
            params.timing_info.final_connection_timing_info = @import("../internal/fetch_timing.zig").ConnectionTimingInfo.noConnection(params.timing_info.post_redirect_start_time);
            // Stated, likewise: no network request was sent, so the final
            // network-request and network-response start times (which only
            // HTTP-network fetch sets) are the moment the cache answered -
            // as Gecko reports a cache hit's requestStart and responseStart
            // (its cacheReadStart) and Blink a cache hit's load timing - so
            // connectEnd <= requestStart <= responseStart <= responseEnd
            // holds (resource-timing-level1.sub.html, 21/21 in Edge 159,
            // wpt.fyi run 4884359317028864). Left 0, both read below
            // fetchStart.
            const answered = getCurrentTimeMs();
            params.timing_info.final_network_request_start_time = answered;
            params.timing_info.final_network_response_start_time = answered;
            return .{ .response = stored };
        },
        // 26.1: another fetch's response for the key is on its way - none
        // of this run's headers are sent; the next run makes them again.
        .wait => |in_flight| {
            for (added.items) |header| allocator.free(header.value);
            return .{ .wait = in_flight };
        },
        // 11.1: "If httpRequest's cache mode is "only-if-cached", then
        // return a network error."
        .network_error => {
            const failed = try internal_response.networkError(allocator);
            for (added.items) |header| allocator.free(header.value);
            return .{ .response = failed };
        },
        .network => |n| blk: {
            validators = .{ .etag = n.if_none_match, .date = n.if_modified_since };
            break :blk n.transaction;
        },
    };
    errdefer if (transaction) |*t| t.deinit();
    // 26.2.2.2.1-2: the stored response's validators (borrowed from it, which
    // the transaction holds).
    if (validators.etag) |etag| try addHeader(allocator, &added, "If-None-Match", etag);
    if (validators.date) |date| try addHeader(allocator, &added, "If-Modified-Since", date);

    // Emulated network conditions (CDP Network.emulateNetworkConditions*):
    // evaluated right before the network request (below the HTTP cache, as
    // Chrome's ThrottlingNetworkTransaction sits below HttpCache::Transaction).
    // In a page's process the cache is not asked yet: the browser's does both.
    const net_cond = try networkConditionsOf(allocator, request);
    const asks_browser = if (request.network) |context| context.channel != null else false;
    if (net_cond.offline and !asks_browser and !options.may_be_held) {
        const failed = try internal_response.networkErrorWith(allocator, .internet_disconnected);
        if (transaction) |*t| t.deinit();
        for (added.items) |header| allocator.free(header.value);
        return .{ .response = failed };
    }

    // A body made from a file-backed Blob or FormData whose bytes were never
    // read: the network takes a body as bytes, and this one's are not here
    // (fetch(), XMLHttpRequest, keepalive and form submission read such a
    // body before the fetch starts - lane blobsrc2, finding 3c). Sent as it
    // is it would go out empty under its file's Content-Length; it is a
    // network error instead, as a body that cannot be read is (Fetch
    // "transmit request body": the body's stream errors).
    if (request.body) |body| if (body == .body and body.body.lazy != null) {
        const failed = try internal_response.networkError(allocator);
        if (kept) |stored| stored.deinit();
        if (transaction) |*t| t.deinit();
        for (added.items) |header| allocator.free(header.value);
        return .{ .response = failed };
    };

    // HTTP-network fetch, step 1: Build NetworkRequest from InternalRequest
    var network_request = buildNetworkRequest(allocator, request, added.items) catch {
        return HttpFetchError.OutOfMemory;
    };
    network_request.require_http2 = require_http2;
    // HTTP-network fetch step 5: "obtain a connection" given
    // forceNewConnection - isNewConnectionFetch, as step 11.2 passes it.
    network_request.force_new_connection = options.is_new_connection_fetch;
    network_request.emulated_latency_ms = net_cond.latency_ms;
    network_request.max_recv_speed_bps = net_cond.download_bps;
    network_request.max_send_speed_bps = net_cond.upload_bps;
    network_request.offline = net_cond.offline;
    if (asks_browser) {
        @branchHint(.unlikely);
        network_request.nobodys = isNobodys(request);
        network_request.cache = cacheAskOf(request, options);
        network_request.password_ask = passwordAskOf(request, options, added.items);
    }
    return .{ .network = .{ .request = network_request, .cache = transaction, .stored = kept } };
}

/// Steps 24-26 as the browser's process runs them for `request` (network/relay_cache.zig).
/// Null: no network partition key, no cache.
fn cacheAskOf(request: *const InternalRequest, options: HttpFetchOptions) ?NetworkRequest.CacheAsk {
    return .{
        .partition = request.network_partition_key orelse return null,
        .mode = http_cache.effectiveMode(request),
        .credentialed = httpNetworkFetchUsesCookies(request),
        .may_wait = options.may_wait_for_cache,
        .hold = safelistCheckMayApply(request),
    };
}

/// What the browser's process does with the `Authorization` that step 8.21.2 added
/// (network/relay_passwords.zig): it remembers the password that this authentication fetch has,
/// or puts a remembered one there. Null: none was added, or there is no key to remember it by.
fn passwordAskOf(request: *const InternalRequest, options: HttpFetchOptions, added: []const NetworkRequest.Header) ?NetworkRequest.PasswordAsk {
    const partition = request.network_partition_key orelse return null;
    for (added) |header| if (std.mem.eql(u8, header.name, "Authorization")) {
        return .{ .partition = partition, .realm = if (header.value.len == 0) null else options.authentication_realm };
    };
    return null;
}

/// This process remembers `credentials` for `realm` at `request`'s URL: the credentials that
/// this realm's challenge is answered with, unless the author gave the request its own. (A
/// page's process does not: the browser's does, as the request comes, `passwordAskOf`.)
fn rememberPassword(allocator: Allocator, request: *const InternalRequest, realm: []const u8, credentials: Credentials) HttpFetchError!void {
    if (request.header_list.contains("Authorization")) return;
    const context = request.network orelse return;
    const partition = request.network_partition_key orelse return;
    if (context.channel != null) return;
    const origin = try origins.serializedOriginOf(allocator, request.currentUrl());
    defer allocator.free(origin);
    // Chromium's ResetAuth associates the realm/path before retrying.
    // The store is optional: allocation failure only prevents reuse.
    context.auth_entries.put(partition, origin, realm, urlPath(request.currentUrl()), credentials.username, credentials.password) catch {};
}

pub const HttpNetworkFinish = union(enum) {
    response: *InternalResponse,
    /// Owns the Basic challenge's realm. The driver schedules Start again.
    authentication_retry: []u8,
    /// Step 15.3.2 / 16.4: "prompt the end user" - a username and password
    /// for this challenge are asked of whoever can answer (the FetchJob's
    /// `.auth` step); `promptAnswered` goes on with the answer.
    prompt: Prompt,
    /// Step 17: a 421 on a connection that was not new. The driver schedules
    /// Start again with isNewConnectionFetch true (the response is gone).
    new_connection_retry,
};

/// A challenge waiting for its prompt's answer (`HttpNetworkFinish.prompt`).
/// OWNS `response` (the 401 or 407) and `realm`, until `promptAnswered`.
pub const Prompt = struct {
    response: *InternalResponse,
    /// The Basic challenge's realm (OWNED).
    realm: []u8,
    source: enum { server, proxy },

    pub fn deinit(self: Prompt, allocator: Allocator) void {
        allocator.free(self.realm);
        self.response.deinit();
    }
};

/// What the prompt was answered with.
pub const PromptAnswer = union(enum) {
    /// Nobody answered: there is no prompting UI (a host that defers - CDP's
    /// continueWithAuth Default - is the same).
    none,
    /// The end user declined (CDP's CancelAuth).
    cancel,
    /// A username and password (BORROWED for the call; kept by the caller
    /// for the retry, `HttpFetchOptions.prompted`).
    credentials: Credentials,
};

/// Steps 15.3.2-15.4 and 16.4-16.5 once the prompt is answered: the
/// challenge's response is handed on (no answer, or declined), or the
/// request goes again - `.authentication_retry` with the realm for a 401
/// (step 15.4: HTTP-network-or-cache fetch given fetchParams and true), the
/// same for a 407 (16.5: given fetchParams; the caller keeps the
/// proxy-authentication entry). Consumes `prompt`.
pub fn promptAnswered(allocator: Allocator, params: *FetchParams, prompt: Prompt, answer: PromptAnswer) HttpFetchError!HttpNetworkFinish {
    const request = params.request;
    switch (answer) {
        .none, .cancel => {
            allocator.free(prompt.realm);
            if (prompt.source == .proxy) return unansweredProxyChallenge(allocator, request, prompt.response);
            return .{ .response = prompt.response };
        },
        .credentials => |credentials| {
            // 15.3.1 / 16.3: canceled while the user was asked.
            if (params.isCanceled()) {
                const failed = if (params.controller.isAborted()) try internal_response.abortedNetworkError(allocator) else try internal_response.networkError(allocator);
                prompt.deinit(allocator);
                return .{ .response = failed };
            }
            if (prompt.source == .server) {
                // The credentials for this realm, kept as a browser's auth
                // cache keeps them (Chromium's HttpAuthCache: later
                // requests in its protection space send them at once).
                try rememberPassword(allocator, request, prompt.realm, credentials);
            }
            prompt.response.deinit(); // a streaming challenge's body goes before the retry
            return .{ .authentication_retry = prompt.realm };
        },
    }
}

/// The server answered `request` with a 401, which had gone out with `sent` as its header
/// list: the password in it is refused, and is remembered no longer - unless another one has
/// been given in its place since. An authentication fetch's (`options`), of which the realm
/// is known, or one that was remembered. Every engine forgets it at the challenge: Chromium's
/// HttpAuthController::InvalidateRejectedAuthFromCache, Gecko's
/// nsHttpChannelAuthProvider::GetCredentialsForChallenge ("clearing bad auth cache entry").
pub fn forgetRefusedPassword(allocator: Allocator, request: *const InternalRequest, options: HttpFetchOptions, sent: []const NetworkRequest.Header) Allocator.Error!void {
    const context = request.network orelse return;
    const partition = request.network_partition_key orelse return;
    // (The author's own is not the browser's.)
    if (context.auth_entries.isEmpty() or request.header_list.contains("Authorization")) return;
    const refused = for (sent) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "Authorization")) break header.value;
    } else return;
    const url = request.currentUrl();
    const origin = try origins.serializedOriginOf(allocator, url);
    defer allocator.free(origin);
    if (options.is_authentication_fetch) if (options.authentication_realm) |realm| {
        const of_url = if (options.prompted == null) try urlCredentials(allocator, url) else null;
        defer if (of_url) |its| its.deinit(allocator);
        const given: Credentials = options.prompted orelse if (of_url) |its| .{ .username = its.username, .password = its.password } else return;
        return context.auth_entries.removeMatching(partition, origin, realm, given.username, given.password);
    };
    const kept = (try context.auth_entries.lookup(allocator, partition, origin, urlPath(url))) orelse return;
    defer kept.deinit(allocator);
    const value = try basicValue(allocator, kept.username, kept.password);
    defer allocator.free(value);
    if (std.mem.eql(u8, value, refused)) context.auth_entries.removeMatching(partition, origin, kept.realm, kept.username, kept.password);
}

/// Whether somebody is asked for a name and a password for `request`: its
/// traversable for user prompts, as steps 15 and 16 have it, or, of a request
/// that has none, an observer that answers for one. Deviation, stated: a
/// worker's request asks no user, for there is no window to ask in, and a
/// DevTools client that gives passwords needs none. Chrome 160 asks it for a
/// dedicated, a shared and a service worker's request (GitHub #1736); with no
/// such client a worker's 401 is handed on, as the text has it.
fn asksForPassword(request: *const InternalRequest) bool {
    return request.traversable_for_user_prompts == .traversable or request.observer_answers_prompts;
}

/// Whether HTTP-network-or-cache fetch will prompt the end user (step
/// 15.3.2 for a 401, 16.4 for a 407) for a network answer of `status` and
/// `headers` - asked as the answer arrives, before Fetch reads it, so a host
/// that answers prompts hears the challenge before anything holds the
/// response (Chrome's URLLoader raises OnAuthRequired before
/// OnReceiveResponse, and DevTools' authRequired comes before the
/// response stage). The same conditions as `httpNetworkOrCacheFetchFinish`
/// (step 17's 421 and every other status: no). The challenge's Basic realm,
/// OWNED.
pub fn wouldPrompt(allocator: Allocator, params: *FetchParams, options: HttpFetchOptions, status: u16, headers: []const NetworkResponse.Header) Allocator.Error!?struct { source: enum { server, proxy }, realm: []u8 } {
    const request = params.request;
    if (params.isCanceled()) return null;
    if (status == 407) {
        if (!asksForPassword(request)) return null;
        const realm = (try basicChallengeRealmIn(allocator, headers, "Proxy-Authenticate")) orelse return null;
        return .{ .source = .proxy, .realm = realm };
    }
    if (status != 401) return null;
    if (request.response_tainting == .cors or !httpNetworkFetchUsesCookies(request) or
        !asksForPassword(request)) return null;
    // 15.2: a stream body with no source is a network error, never a prompt.
    if (request.body) |body| if (body == .body and body.body.source == .none) return null;
    // 15.3, as httpNetworkOrCacheFetchFinish reads it (the stated deviation
    // there): no prompt when the URL's credentials are tried first.
    if (request.use_url_credentials and !options.is_authentication_fetch and urlHasCredentials(request.currentUrl())) return null;
    const realm = (try basicChallengeRealmIn(allocator, headers, "WWW-Authenticate")) orelse return null;
    return .{ .source = .server, .realm = realm };
}

/// HTTP-network-or-cache fetch 15 (formerly 14): a 401 challenge, and 16, a
/// 407. Consumes the response on every path; never starts I/O or runs a
/// callback itself.
pub fn httpNetworkOrCacheFetchFinish(allocator: Allocator, params: *FetchParams, options: HttpFetchOptions, response: *InternalResponse) HttpFetchError!HttpNetworkFinish {
    errdefer response.deinit();
    const request = params.request;
    if (response.status == 421) return misdirectedRequest(allocator, params, options, response);
    if (response.status == 407) return proxyAuthenticationRequired(allocator, params, response);
    if (response.status != 401) return .{ .response = response };
    // Step 15.2.1's replay restriction also applies to a worker's actionable
    // challenge. Chromium URLLoader::OnAuthRequired rejects a Fetch stream
    // before checking the prompt policy (services/network/url_loader.cc).
    // Chrome passes request-upload.h2.any.worker.html at wpt.fyi 0f26972422;
    // Firefox/Safari do not implement streaming uploads. Golden rule 2:
    // follow the implementing browser even without a traversable, or with
    // CORS credentials. A bare/unsupported 401 does not request a replay.
    if (httpNetworkFetchUsesCookies(request)) {
        if (request.body) |body| if (body == .body and body.body.source == .none) {
            if (try basicChallengeRealm(allocator, &response.header_list)) |realm| {
                defer allocator.free(realm);
                const failed = if (params.controller.isAborted()) try internal_response.abortedNetworkError(allocator) else try internal_response.networkError(allocator);
                response.deinit();
                return .{ .response = failed };
            }
        };
    }
    if (request.response_tainting == .cors or !httpNetworkFetchUsesCookies(request) or
        !asksForPassword(request)) return .{ .response = response };
    // Cancellation wins before a challenge can cause another request.
    if (params.isCanceled()) {
        const failed = if (params.controller.isAborted()) try internal_response.abortedNetworkError(allocator) else try internal_response.networkError(allocator);
        response.deinit();
        return .{ .response = failed };
    }
    // 15.2: a stream with no source cannot be sent a second time.
    if (request.body) |body| if (body == .body and body.body.source == .none) {
        const failed = try internal_response.networkError(allocator);
        response.deinit();
        return .{ .response = failed };
    };
    // 15.3: "If request's use-URL-credentials flag is unset or
    // isAuthenticationFetch is true, then": prompt the end user (15.3.2) -
    // whoever can answer for one (`.prompt`: a host's handler, CDP's
    // Fetch.authRequired; with nobody, `promptAnswered(.none)` hands the 401
    // on, there being no prompting UI). Only a Basic challenge can be
    // answered: another scheme's 401 is handed on as it is.
    //
    // Deviation, stated - user ruling 2026-11-28 (golden rule 2, no newer
    // spec involved: the step dates from the 2015 authentication-fetch design,
    // and all three browsers agree): with the use-URL-credentials flag set
    // and NO credentials in the URL, the prompt comes now, at the first 401.
    // The spec text skips 15.3 there and runs 15.4's authentication fetch,
    // which sends the same request again (8.21.2.3 has no URL credentials to
    // add) and prompts at ITS 401 - two requests before any prompt. Probe,
    // lane netnav2 2026-11-28: a top-level navigation to a 401 Basic URL
    // with no credentials reached the server ONCE in Chrome 157.0.8103.51,
    // Firefox 161.0 and Safari 27.0. Chromium's HttpAuthController::
    // SelectNextAuthIdentityToTry (net/http/http_auth_controller.cc, at
    // cba22be200dd) tries the URL's identity, then the auth cache, then
    // default credentials, then none - the prompt - and resends nothing
    // first; Gecko's nsHttpChannelAuthProvider::GetCredentialsForChallenge
    // (netwerk/protocol/http/nsHttpChannelAuthProvider.cpp, at f6fd4acd62d4)
    // takes the URL's identity at the first challenge, then the auth cache
    // entry, then PromptForIdentity. With credentials in the URL, 15.4 runs as
    // written: the request goes again with them (both browsers sent it
    // twice, the second with the URL's `Authorization`).
    const url_creds = if (request.use_url_credentials and !options.is_authentication_fetch)
        try urlCredentials(allocator, request.currentUrl())
    else
        null;
    if (url_creds == null) {
        const challenge_realm = (try basicChallengeRealm(allocator, &response.header_list)) orelse return .{ .response = response };
        return .{ .prompt = .{ .response = response, .realm = challenge_realm, .source = .server } };
    }
    const credentials = url_creds.?;
    defer credentials.deinit(allocator);
    const realm = (try basicChallengeRealm(allocator, &response.header_list)) orelse return .{ .response = response };
    errdefer allocator.free(realm);
    // 15.2.2: the body safely extracted again from its source.
    try reextractBody(request);
    try rememberPassword(allocator, request, realm, .{ .username = credentials.username, .password = credentials.password });
    response.deinit(); // Drops a streaming 401 body before the retry.
    return .{ .authentication_retry = realm };
}

/// HTTP-network-or-cache fetch step 16, a 407 (Proxy Authentication
/// Required): "1. If request's traversable for user prompts is
/// "no-traversable", then return a network error. ... 3. If fetchParams is
/// canceled, then return the appropriate network error for fetchParams. 4.
/// Prompt the end user as appropriate in request's traversable for user
/// prompts and store the result as a proxy-authentication entry. 5. Set
/// response to the result of running HTTP-network-or-cache fetch given
/// fetchParams." The prompt is `.prompt` (source proxy): a Basic
/// `Proxy-Authenticate` challenge is asked of whoever can answer, and with
/// nobody - there is no prompting UI - it ends as `unansweredProxyChallenge`.
/// Consumes `response`.
fn proxyAuthenticationRequired(allocator: Allocator, params: *FetchParams, response: *InternalResponse) HttpFetchError!HttpNetworkFinish {
    const request = params.request;
    // 16.1.
    if (!asksForPassword(request)) {
        const failed = try internal_response.networkError(allocator);
        response.deinit();
        return .{ .response = failed };
    }
    // 16.3.
    if (params.isCanceled()) {
        const failed = if (params.controller.isAborted()) try internal_response.abortedNetworkError(allocator) else try internal_response.networkError(allocator);
        response.deinit();
        return .{ .response = failed };
    }
    const realm = (try basicChallengeRealmOf(allocator, &response.header_list, "Proxy-Authenticate")) orelse return unansweredProxyChallenge(allocator, request, response);
    return .{ .prompt = .{ .response = response, .realm = realm, .source = .proxy } };
}

/// A 407 that nobody answered. For an http: URL it is the response, which the
/// proxy gave in the site's place. For an https: URL it is a network error: it
/// is the proxy's answer to CONNECT (network/curl_backend.zig), which is no
/// response of the site's (RFC 9110 9.3.6) - or the site's own, which no site
/// has a proxy's password to ask for. Chrome 160 fails the first with
/// ERR_INVALID_AUTH_CREDENTIALS and the second with ERR_UNEXPECTED_PROXY_AUTH
/// (net/http/http_network_transaction.cc, HandleAuthChallenge). Consumes
/// `response`.
fn unansweredProxyChallenge(allocator: Allocator, request: *const InternalRequest, response: *InternalResponse) HttpFetchError!HttpNetworkFinish {
    if (!std.ascii.startsWithIgnoreCase(request.currentUrl(), "https:")) return .{ .response = response };
    const failed = try internal_response.networkErrorWith(allocator, .invalid_auth_credentials);
    response.deinit();
    return .{ .response = failed };
}

/// HTTP-network-or-cache fetch step 15.2.2's "set request's body to the body
/// of the result of safely extracting request's body's source", for a body
/// that has one (a body made from a ReadableStream has none, and cannot be
/// sent again). This layer's non-stream uploads are already extracted bytes
/// (impls/fetch_body.zig), Blob and FormData included: a fresh body of them,
/// made before the old one goes - never read through its borrowed source.
fn reextractBody(request: *InternalRequest) HttpFetchError!void {
    const body = request.body orelse return;
    if (body != .body) return;
    const Body = @import("../internal/body.zig").Body;
    // A file-backed Blob's (or a FormData with file-backed Files') body has
    // no bytes here: its source is the Blob, and extracting it again makes a
    // body that reads the same file (Fetch "extract a body": a Blob's stream
    // is its get stream) - the same lazy source, retained, never its empty
    // `data` (lane blobsrc2, finding 3c).
    if (body.body.lazy) |lazy| {
        const retained = lazy.retain();
        const replacement = Body.fromLazy(request.allocator, body.body.source, retained, body.body.length) catch |err| {
            retained.release();
            return err;
        };
        body.body.deinit();
        request.body = .{ .body = replacement };
        return;
    }
    const replacement = try Body.fromBytes(request.allocator, body.body.getBytes());
    replacement.source = .{ .bytes = replacement.data.items };
    body.body.deinit();
    request.body = .{ .body = replacement };
}

/// HTTP-network-or-cache fetch step 17, for a 421 (Misdirected Request) -
/// the answer of a server that is not authoritative for the request's
/// origin, as an HTTP/2 connection coalesced across origins can be (RFC 9110
/// 15.5.20: the client may retry on a different connection):
///
/// "If all of the following are true: response's status is 421;
/// isNewConnectionFetch is false; request's body is null, or request's body
/// is non-null and request's body's source is non-null, then: 1. If
/// fetchParams is canceled, then return the appropriate network error for
/// fetchParams. 2. Set response to the result of running HTTP-network-or-
/// cache fetch given fetchParams, isAuthenticationFetch, and true."
///
/// Consumes `response` on every path. The retry sends the body again, from
/// its source (reextractBody: the spec says nothing of the body here, but a
/// second request needs its bytes - step 15.2.2's extraction). Chrome and
/// Firefox retry (request-upload-421.any.js, wpt.fyi runs 4786307730243584 /
/// 4877168468033536); Safari does not (6479119966273536).
fn misdirectedRequest(allocator: Allocator, params: *FetchParams, options: HttpFetchOptions, response: *InternalResponse) HttpFetchError!HttpNetworkFinish {
    const request = params.request;
    if (options.is_new_connection_fetch) return .{ .response = response };
    if (request.body) |body| if (body == .body and body.body.source == .none) return .{ .response = response };
    // 17.1: "If fetchParams is canceled, then return the appropriate network
    // error for fetchParams."
    if (params.isCanceled()) {
        const failed = if (params.controller.isAborted()) try internal_response.abortedNetworkError(allocator) else try internal_response.networkError(allocator);
        response.deinit();
        return .{ .response = failed };
    }
    try reextractBody(request);
    // 17.2: the 421 is replaced by the retry's response (its body, if any is
    // still arriving, goes with it).
    response.deinit();
    return .new_connection_retry;
}

const URLCredentials = struct {
    username: []u8,
    password: []u8,
    fn deinit(self: @This(), allocator: Allocator) void {
        allocator.free(self.username);
        allocator.free(self.password);
    }
};

fn urlCredentials(allocator: Allocator, url: []const u8) Allocator.Error!?URLCredentials {
    const uri = std.Uri.parse(url) catch return null;
    if ((uri.user orelse std.Uri.Component.empty).isEmpty() and (uri.password orelse std.Uri.Component.empty).isEmpty()) return null;
    const username = try std.fmt.allocPrint(allocator, "{f}", .{std.fmt.alt(uri.user orelse std.Uri.Component.empty, .formatRaw)});
    errdefer allocator.free(username);
    return .{ .username = username, .password = try std.fmt.allocPrint(allocator, "{f}", .{std.fmt.alt(uri.password orelse std.Uri.Component.empty, .formatRaw)}) };
}

fn urlHasCredentials(url: []const u8) bool {
    const uri = std.Uri.parse(url) catch return false;
    const user = uri.user orelse std.Uri.Component.empty;
    const password = uri.password orelse std.Uri.Component.empty;
    return !user.isEmpty() or !password.isEmpty();
}

pub fn urlPath(url: []const u8) []const u8 {
    const uri = std.Uri.parse(url) catch return "/";
    const path = switch (uri.path) {
        .raw, .percent_encoded => |p| p,
    };
    return if (path.len == 0) "/" else path;
}

/// Fetch HTTP-network-or-cache 8.21.2. Author headers take precedence. An
/// authentication fetch sends the prompt's answer (`prompted`), else the
/// URL's credentials.
fn appendAuthorization(allocator: Allocator, request: *InternalRequest, authentication_fetch: bool, prompted: ?Credentials, added: *std.ArrayListUnmanaged(NetworkRequest.Header)) HttpFetchError!void {
    if (!httpNetworkFetchUsesCookies(request) or request.header_list.contains("Authorization")) return;
    if (authentication_fetch) {
        if (prompted) |given| return appendBasic(allocator, added, given.username, given.password);
        const credentials = (try urlCredentials(allocator, request.currentUrl())) orelse return;
        defer credentials.deinit(allocator);
        return appendBasic(allocator, added, credentials.username, credentials.password);
    }
    const context = request.network orelse return;
    const partition = request.network_partition_key orelse return;
    if (context.auth_entries.isEmpty() and context.channel == null) return; // No lock, URL parse or allocation.
    if (request.use_url_credentials) {
        const uri = std.Uri.parse(request.currentUrl()) catch return;
        if (!(uri.user orelse std.Uri.Component.empty).isEmpty() or !(uri.password orelse std.Uri.Component.empty).isEmpty()) return;
    }
    const origin = try origins.serializedOriginOf(allocator, request.currentUrl());
    defer allocator.free(origin);
    // A page's process has none, and says where one goes (`passwordAskOf`).
    if (context.channel != null) return addHeader(allocator, added, "Authorization", "");
    const credentials = (try context.auth_entries.lookup(allocator, partition, origin, urlPath(request.currentUrl()))) orelse return;
    defer credentials.deinit(allocator);
    try appendBasic(allocator, added, credentials.username, credentials.password);
}

/// `Authorization: Basic base64(username:password)`, its value OWNED by
/// `added`'s list (freed with it).
fn appendBasic(allocator: Allocator, added: *std.ArrayListUnmanaged(NetworkRequest.Header), username: []const u8, password: []const u8) !void {
    const value = try basicValue(allocator, username, password);
    errdefer allocator.free(value);
    try added.append(allocator, .{ .name = "Authorization", .value = value });
}

/// `Basic base64(username:password)` (RFC 7617). OWNED.
pub fn basicValue(allocator: Allocator, username: []const u8, password: []const u8) Allocator.Error![]u8 {
    const plain = try std.fmt.allocPrint(allocator, "{s}:{s}", .{ username, password });
    defer allocator.free(plain);
    const encoder = std.base64.standard.Encoder;
    const value = try allocator.alloc(u8, "Basic ".len + encoder.calcSize(plain.len));
    @memcpy(value[0..6], "Basic ");
    _ = encoder.encode(value[6..], plain);
    return value;
}

/// RFC 9110 challenge lists: commas inside quoted strings are not separators.
/// Only Basic with a valid realm is supported; other schemes never prompt.
fn basicChallengeRealm(allocator: Allocator, headers: *const HeaderList) !?[]u8 {
    return basicChallengeRealmOf(allocator, headers, "WWW-Authenticate");
}

/// The realm of the first Basic challenge of the `header_name` headers
/// (`WWW-Authenticate`, or a proxy's `Proxy-Authenticate`).
fn basicChallengeRealmOf(allocator: Allocator, headers: *const HeaderList, header_name: []const u8) !?[]u8 {
    for (headers.iterator()) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, header_name)) continue;
        if (try basicRealmOfValue(allocator, header.value)) |realm| return realm;
    }
    return null;
}

/// basicChallengeRealmOf over a network answer's headers, as they came.
fn basicChallengeRealmIn(allocator: Allocator, headers: []const NetworkResponse.Header, header_name: []const u8) !?[]u8 {
    for (headers) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, header_name)) continue;
        if (try basicRealmOfValue(allocator, header.value)) |realm| return realm;
    }
    return null;
}

/// The realm of a Basic challenge in one challenge-list header value
/// (OWNED), or null.
fn basicRealmOfValue(allocator: Allocator, header_value: []const u8) !?[]u8 {
    var is_basic = false;
    var realm: ?[]u8 = null;
    defer if (realm) |r| allocator.free(r);
    var start: usize = 0;
    while (start < header_value.len) {
        var end = start;
        var quoted = false;
        while (end < header_value.len) : (end += 1) {
            const c = header_value[end];
            if (quoted and c == '\\' and end + 1 < header_value.len) {
                end += 1;
                continue;
            }
            if (c == '"') quoted = !quoted;
            if (!quoted and c == ',') break;
        }
        var item = std.mem.trim(u8, header_value[start..end], " \t");
        start = end + 1;
        var token_end: usize = 0;
        while (token_end < item.len and validation.isValidHeaderName(item[token_end .. token_end + 1])) : (token_end += 1) {}
        if (token_end == 0) {
            is_basic = false;
            continue;
        }
        const rest = std.mem.trimStart(u8, item[token_end..], " \t");
        if (rest.len == 0 or rest[0] != '=') {
            if (is_basic and realm != null) {
                const result = realm;
                realm = null;
                return result;
            }
            if (realm) |r| allocator.free(r);
            realm = null;
            is_basic = std.ascii.eqlIgnoreCase(item[0..token_end], "Basic");
            item = rest;
        }
        if (!is_basic) continue;
        const equals = std.mem.indexOfScalar(u8, item, '=') orelse {
            is_basic = false;
            continue;
        };
        const name = std.mem.trim(u8, item[0..equals], " \t");
        const value = std.mem.trim(u8, item[equals + 1 ..], " \t");
        if (!validation.isValidHeaderName(name)) {
            is_basic = false;
            continue;
        }
        var parsed: std.ArrayListUnmanaged(u8) = .empty;
        defer parsed.deinit(allocator);
        if (value.len >= 2 and value[0] == '"' and value[value.len - 1] == '"') {
            var i: usize = 1;
            var valid = true;
            while (i < value.len - 1) : (i += 1) {
                var c = value[i];
                if (c == '\\') {
                    i += 1;
                    if (i >= value.len - 1) {
                        valid = false;
                        break;
                    }
                    c = value[i];
                } else if (c == '"') {
                    valid = false;
                    break;
                }
                if ((c < 0x20 and c != '\t') or c == 0x7f) {
                    valid = false;
                    break;
                }
                try parsed.append(allocator, c);
            }
            if (!valid) {
                is_basic = false;
                continue;
            }
        } else if (validation.isValidHeaderName(value)) {
            try parsed.appendSlice(allocator, value);
        } else {
            is_basic = false;
            continue;
        }
        if (std.ascii.eqlIgnoreCase(name, "realm")) {
            if (realm != null) {
                is_basic = false;
                continue;
            }
            realm = try parsed.toOwnedSlice(allocator);
        }
    }
    if (is_basic and realm != null) {
        const result = realm;
        realm = null;
        return result;
    }
    return null;
}

/// HTTP-network-or-cache fetch step 8's headers for httpRequest: those it
/// appends to the request's header list, gathered for the request sent (each
/// value owned). curl adds `Host` itself. Steps 8.5-8.9 append `Content-Length`
/// here, so the request sent and DevTools' requestWillBeSentExtraInfo carry
/// the same one; curl sends a request's own Content-Length instead of adding
/// its own. (Chrome adds it where it sends the request, from the body it
/// sends: net/http/http_network_transaction.cc BuildRequestHeaders - shown
/// in requestWillBeSentExtraInfo, not in requestWillBeSent, lane netnav2's
/// probe of Chrome 157, 2026-11-28; FetchJob.overrideNetworkRequest measures
/// a DevTools-changed body again.)
fn httpRequestHeaders(allocator: Allocator, request: *InternalRequest, added: *std.ArrayListUnmanaged(NetworkRequest.Header)) !void {
    const list = &request.header_list;
    const given = clientHeaders(request);
    // Whether this hop's URL is potentially trustworthy, decided once: the
    // Fetch Metadata headers (8.13), the codings Accept-Encoding offers (8.20)
    // and the client hints all depend on it.
    const trustworthy = fetch_metadata.isPotentiallyTrustworthyUrl(request.currentUrl());
    // 8.5. Let contentLength be httpRequest's body's length, if httpRequest's
    //      body is non-null; otherwise null. (A body made from a
    //      ReadableStream has a null length.)
    const content_length: ?u64 = if (request.body) |b| switch (b) {
        .bytes => |bytes| bytes.len,
        .body => |body| body.length,
    } else null;
    // 8.6. Let contentLengthHeaderValue be null.
    var content_length_header_value: ?[]const u8 = null;
    var length_buffer: [20]u8 = undefined;
    // 8.7. If httpRequest's body is null and httpRequest's method is `POST`
    //      or `PUT`, then set contentLengthHeaderValue to `0`.
    if (request.body == null and (std.mem.eql(u8, request.method, "POST") or std.mem.eql(u8, request.method, "PUT"))) {
        content_length_header_value = "0";
    }
    // 8.8. If contentLength is non-null, then set contentLengthHeaderValue
    //      to contentLength, serialized and isomorphic encoded.
    if (content_length) |length| content_length_header_value = std.fmt.bufPrint(&length_buffer, "{d}", .{length}) catch unreachable;
    // 8.9. If contentLengthHeaderValue is non-null, then append
    //      (`Content-Length`, contentLengthHeaderValue) to httpRequest's
    //      header list. (It is a forbidden request-header, so no author list
    //      has one; a list that does - the user agent's own - keeps it, and
    //      the request never carries two.)
    if (content_length_header_value) |value| if (!list.contains("Content-Length")) {
        try addHeader(allocator, added, "Content-Length", value);
    };
    // 8.11. If httpRequest's referrer is a URL, append (`Referer`, it
    //       serialized and isomorphic encoded).
    if (request.referrer == .url) try addHeader(allocator, added, "Referer", request.referrer.url);
    // 8.12. Append a request `Origin` header for httpRequest.
    if (!has(given, "Origin")) if (try requestOriginHeader(allocator, request, request.referrer_policy)) |origin_value| {
        added.append(allocator, .{ .name = "Origin", .value = origin_value }) catch |err| {
            allocator.free(origin_value);
            return err;
        };
    };
    // 8.13. Append the Fetch metadata headers for httpRequest - to the
    //       request sent, as the headers above: each hop's own.
    var metadata_input = fetch_metadata.Input.of(request);
    metadata_input.trustworthy = trustworthy;
    if (try fetch_metadata.headersFor(allocator, metadata_input)) |metadata| {
        try addHeader(allocator, added, "Sec-Fetch-Dest", metadata.dest);
        try addHeader(allocator, added, "Sec-Fetch-Mode", metadata.mode);
        try addHeader(allocator, added, "Sec-Fetch-Site", metadata.site);
        if (metadata.user) |user| try addHeader(allocator, added, "Sec-Fetch-User", user);
    }
    // Global Privacy Control 3.3, whose place among these steps nothing says: no part of the
    // request that a service worker sees, as the Fetch metadata is none.
    if (saysPrivacyControl(request) and !list.contains(privacy_control_name) and !has(given, privacy_control_name)) try addHeader(allocator, added, privacy_control_name, "1");
    // 8.14. The prefetch purpose is added after the CORS header decision.
    if (request.initiator == .prefetch) try addHeader(allocator, added, "Sec-Purpose", "prefetch");
    // 8.15. If httpRequest's header list does not contain `User-Agent`,
    //       append (`User-Agent`, the environment default `User-Agent`
    //       value).
    if (!list.contains("User-Agent")) try addHeader(allocator, added, "User-Agent", userAgentOf(request));
    // Browser-selected HTTP/1.1 header (permitted by Fetch 4.6 step 8.20):
    // Chrome 154, Firefox 157 and Safari 27 pass all eight referrer-policy
    // generic/subresource-test header checks at WPT cc74d2669f. Add it only
    // to the network headers; libcurl filters Connection for HTTP/2 and /3.
    if (!list.contains("Connection")) try addHeader(allocator, added, "Connection", "keep-alive");
    // 8.16. A conditional request in cache mode "default" is "no-store".
    var cache_mode = request.cache_mode;
    if (cache_mode == .default) {
        for ([_][]const u8{ "If-Modified-Since", "If-None-Match", "If-Unmodified-Since", "If-Match", "If-Range" }) |name| {
            if (list.contains(name)) cache_mode = .no_store;
        }
    }
    // 8.17. "no-cache": (`Cache-Control`, `max-age=0`), unless the request
    //       has one or its prevent-modification flag is set.
    if (cache_mode == .no_cache and !request.prevent_no_cache_cache_control_header_modification and !list.contains("Cache-Control")) {
        try addHeader(allocator, added, "Cache-Control", "max-age=0");
    }
    // 8.18. "no-store" and "reload": `Pragma` and `Cache-Control` both
    //       `no-cache`, each unless the request has one.
    if (cache_mode == .no_store or cache_mode == .reload) {
        if (!list.contains("Pragma")) try addHeader(allocator, added, "Pragma", "no-cache");
        if (!list.contains("Cache-Control")) try addHeader(allocator, added, "Cache-Control", "no-cache");
    }
    // 8.19. If httpRequest's header list contains `Range`, then append
    //       (`Accept-Encoding`, `identity`).
    if (list.contains("Range")) try addHeader(allocator, added, "Accept-Encoding", "identity");
    // 8.20. "Modify httpRequest's header list per HTTP. Do not append a given
    //       header if httpRequest's header list contains that header's
    //       name": RFC 9110 12.5.3's Accept-Encoding, the content codings
    //       HTTP-network fetch undoes - the content coding table's - "br"
    //       and "zstd" only to a potentially trustworthy URL, as Chromium
    //       (SetAcceptEncodingIfMissing: "cryptographic or localhost") and
    //       Firefox (network.http.accept-encoding.secure) send them. A Range
    //       request has 8.19's `identity` already.
    if (!list.contains("Accept-Encoding") and !list.contains("Range")) {
        try addHeader(allocator, added, "Accept-Encoding", content_coding.acceptEncoding(trustworthy));
    }
    // 8.21. If includeCredentials is true, then:
    if (httpNetworkFetchUsesCookies(request)) {
        // 8.21.1. Append a request `Cookie` header for httpRequest.
        //         (In a page's process the browser's fills it in.)
        if (!has(given, "Cookie")) if (cookies.factsFor(request) != null) {
            try addHeader(allocator, added, "Cookie", "");
        } else if (try cookies.requestCookieHeader(allocator, request)) |value| {
            added.append(allocator, .{ .name = "Cookie", .value = value }) catch |err| {
                allocator.free(value);
                return err;
            };
        };
        // 8.21.2 follows in Start, using its authentication-fetch option.
    }
    // Client Hints Infrastructure 6: "within step 8, after substep 23, run
    // append client hints to request".
    try appendClientHints(allocator, request, added, trustworthy);
}

/// The headers that a DevTools client gave `request`, among its own, or null
/// for the request that has none, of which nothing more is asked. A page can
/// set none of the names that step 8 looks for here. The client's is sent in
/// the place of the browser's own: one line, not two (GitHub #1752, [ruling
/// cmds1-49]: Firefox 162 the same; of two cookies Chrome 160 and WebKit 27.2
/// send the jar's).
fn clientHeaders(request: *const InternalRequest) ?*const HeaderList {
    return if (request.has_client_headers) &request.header_list else null;
}

fn has(given: ?*const HeaderList, name: []const u8) bool {
    return if (given) |headers| headers.contains(name) else false;
}

/// Client Hints Infrastructure 5 "append client hints to request", for the
/// low-entropy hints only (7.3: Sec-CH-UA, -Mobile, -Platform; Save-Data's
/// empty value is omitted; Accept-CH and Critical-CH, which would add a
/// settings object's hint set, are queue 272). [ruling net2-7] Q1: on
/// secure-context requests a document makes - not a worker's, as Chrome 157
/// sent none from a dedicated worker's fetch or for its script
/// (wpt-results/lanes/net2/probes/headers-247); Firefox and Safari ship no
/// UA-CH. The values are user_agent.zig's (UA-CH 3.1, 3.7, 3.9). Each hop
/// computes them again, which is HTTP-redirect fetch's "remove client hints
/// from redirect if needed": a header step 8 added never follows a redirect.
pub fn appendClientHints(allocator: Allocator, request: *const InternalRequest, added: *std.ArrayListUnmanaged(NetworkRequest.Header), trustworthy: bool) !void {
    // 1. A non-subresource request for a "sharedworker" or "worker"
    //    destination gets none (nor, in Chrome, a worker's own requests).
    switch (wireInitiator(request)) {
        .navigation, .document => {},
        .worker, .worker_script, .preflight, .client => return,
    }
    // UA-CH 7.1: "Client Hints will not be delivered to non-secure
    // endpoints" (RFC 8942 2.2.1).
    if (!trustworthy) return;
    // 2-5. The hint set: the low-entropy hint table (3, the settings object's
    //      Accept-CH cache, is queue 272's).
    // 6.1. Permissions Policy "should request be allowed to use feature?"
    //      for ch-ua, ch-ua-mobile and ch-ua-platform: TODO(queue 272) - Crane
    //      has no ch-* policy-controlled features yet; their default
    //      allowlist is "*" (Client Hints Infrastructure 7.2), which allows
    //      every origin unless a policy narrows it.
    // The values: Crane's own (user_agent.zig) - or, under a host's user
    // agent override, its metadata, and none at all when it carries none, as
    // Chrome 157's UpdateNavigationRequestClientUaHeadersImpl
    // (content/browser/client_hints/client_hints.cc: "if devtools says to
    // override client hints but provides no value, disable them") and
    // FrameFetchContext::AddClientHintsIfNecessary (Blink: "Only send User
    // Agent hints if the info is available") do; CDP's
    // Emulation.setUserAgentOverride: "`userAgentMetadata` must be set for
    // Client Hint headers to be sent" (GH #501).
    const override = userAgentOverrideOf(request);
    const given = clientHeaders(request);
    if (override.user_agent != null) {
        const metadata = override.user_agent_metadata orelse return;
        // 6.3-6.5. Append each hint's value.
        if (!has(given, "sec-ch-ua")) try addOwnedHeader(allocator, added, "sec-ch-ua", try user_agent.serializeBrandList(allocator, metadata.brands));
        if (!has(given, "sec-ch-ua-mobile")) try addHeader(allocator, added, "sec-ch-ua-mobile", if (metadata.mobile) "?1" else "?0");
        if (!has(given, "sec-ch-ua-platform")) try addOwnedHeader(allocator, added, "sec-ch-ua-platform", try user_agent.serializeString(allocator, metadata.platform));
        return;
    }
    // 6.3-6.5. Append each hint's value.
    if (!has(given, "sec-ch-ua")) try addHeader(allocator, added, "sec-ch-ua", user_agent.sec_ch_ua);
    if (!has(given, "sec-ch-ua-mobile")) try addHeader(allocator, added, "sec-ch-ua-mobile", user_agent.sec_ch_ua_mobile);
    if (!has(given, "sec-ch-ua-platform")) try addHeader(allocator, added, "sec-ch-ua-platform", user_agent.sec_ch_ua_platform);
}

/// `value` (OWNED by `allocator`) appended as a header `added` then owns.
fn addOwnedHeader(allocator: Allocator, added: *std.ArrayListUnmanaged(NetworkRequest.Header), name: []const u8, value: []u8) !void {
    added.append(allocator, .{ .name = name, .value = value }) catch |err| {
        allocator.free(value);
        return err;
    };
}

/// Who builds `request`, in Chrome's terms (network/wire_order.zig): a
/// navigation, a document's renderer, a worker's, or a worker's own script.
fn wireInitiator(request: *const InternalRequest) network.wire_order.Initiator {
    if (request.preflight_of != null) return .preflight;
    if (request.mode == .navigate) return .navigation;
    switch (request.destination) {
        .worker, .sharedworker, .serviceworker => return .worker_script,
        else => {},
    }
    // A worker global's requests carry its user agent client (populate
    // request from client gives it only to a global that is not a Window).
    if (request.user_agent_client != null) return .worker;
    return .document;
}

/// Whether a request to `url` is offered every content coding (see 8.20):
/// its origin is potentially trustworthy (Secure Contexts 3.1: https, wss, a
/// loopback address, localhost).
pub fn advertisesEveryCoding(url: []const u8) bool {
    const parts = csp_check.urlParts(url);
    return referrer_policy.determine_referrer.isPotentiallyTrustworthyOrigin(parts.scheme, parts.host orelse "");
}

fn addHeader(allocator: Allocator, added: *std.ArrayListUnmanaged(NetworkRequest.Header), name: []const u8, value: []const u8) !void {
    const copy = try allocator.dupe(u8, value);
    added.append(allocator, .{ .name = name, .value = copy }) catch |err| {
        allocator.free(copy);
        return err;
    };
}

/// The default `User-Agent` value of a Browser that sets none
/// (internal/user_agent.zig).
pub const default_user_agent = user_agent.default_user_agent;

/// The environment default `User-Agent` value of `request`'s client: its
/// Browser's (its network context's), or the default for a request no
/// Browser made. BORROWED for the Browser's life.
pub fn userAgentOf(request: *const InternalRequest) []const u8 {
    if (userAgentOverrideOf(request).user_agent) |ua| return ua;
    const context = request.network orelse return default_user_agent;
    return context.userAgent();
}

/// Global Privacy Control 3.3's field, whose one value is "1".
pub const privacy_control_name = "Sec-GPC";

/// Whether `request` has it: what its page has, or for a request that no page makes what the
/// Browser was asked for.
pub fn saysPrivacyControl(request: *const InternalRequest) bool {
    if (request.global_privacy_control) |said| return said;
    const context = request.network orelse return false;
    return context.privacyControl();
}

/// A tab's user agent override - a host's emulation of another browser
/// (CDP's Emulation.setUserAgentOverride and Network.setUserAgentOverride;
/// WebDriver BiDi's emulation.setUserAgentOverride): the `User-Agent` and
/// `Accept-Language` its requests send instead of the Browser's. Chrome
/// applies it to every request the tab makes, its workers' included where
/// the request carries the client (content/browser/devtools/protocol/
/// emulation_handler.cc ApplyOverrides; the network service's request
/// headers). Null fields: no override.
pub const UserAgentOverride = struct {
    user_agent: ?[]const u8 = null,
    accept_language: ?[]const u8 = null,
    /// The tab's DevTools extra headers (CDP Network.setExtraHTTPHeaders),
    /// which every request of its documents carries - set by FetchJob.start
    /// before main fetch, so before CORS (lane mcp1). None for a worker
    /// client: Chrome's page session does not reach a worker's requests.
    extra_headers: []const ExtraHeader = &.{},
    /// Emulated network conditions (CDP Network.emulateNetworkConditions*):
    /// URL-matched rules, the first match winning.
    network_rules: []const NetworkRule = &.{},
    /// The user agent override's client hints (CDP's userAgentMetadata),
    /// read only with `user_agent`: null then means the override carries
    /// none, and no UA client hint is sent (Chrome). BORROWED as the strings.
    user_agent_metadata: ?*const user_agent.Metadata = null,
    /// For the opening handshake of a WebSocket alone, of a dedicated worker:
    /// the languages and the extra headers that its tab had when it was made.
    /// Its requests carry its own session's only (above), and its handshakes
    /// the tab's too, as Chrome 160's do (GitHub #1706; src/websocket/
    /// client_headers.zig).
    handshake_accept_language: ?[]const u8 = null,
    handshake_extra_headers: []const ExtraHeader = &.{},
    /// The tab these overrides are of - its top-level traversable's
    /// navigable id - for a request made now from them and fetched away
    /// from its Window (a navigation's, a Window's worker's script request):
    /// the request's traversable for user prompts (request.Traversable.tab).
    /// Null where no tab is (a worker realm's).
    traversable: ?u64 = null,
};

/// One DevTools extra header.
pub const ExtraHeader = internal_request.ExtraHeader;
pub const NetworkConditions = internal_request.NetworkConditions;
pub const NetworkRule = internal_request.NetworkRule;

/// Reads the override of the tab a Window client (`traversable`: the Window
/// that stands in for its navigable in the request's traversable for user
/// prompts, request.Traversable.window) is in - or, given a worker client's global (the
/// request's user agent client), the copy of its tab's override the worker
/// took when it was made (Chrome's dedicated worker creation params). The tab's state is HTML's - its
/// top-level traversable's - which fetch does not import, so its owner
/// installs the reader once, at process start. BORROWED strings, valid for
/// the request's step.
pub const UserAgentOverrideReader = *const fn (traversable: *anyopaque) UserAgentOverride;

/// The same for every Browser: installed once, while the process starts (a
/// Hook slot: the process module - fetch sits below html).
var user_agent_override_reader: Hook(?UserAgentOverrideReader) = .init(null);

/// Install the reader at process start. Idempotent.
pub fn installUserAgentOverrideReader(reader: UserAgentOverrideReader) void {
    user_agent_override_reader.install(reader);
}

/// `request`'s tab's override, if it has one: the copy it was made with (a
/// navigation's, a worker script's: InternalRequest.override_snapshot), or
/// else its client's tab's, read now.
pub fn userAgentOverrideOf(request: *const InternalRequest) UserAgentOverride {
    if (request.override_snapshot) |snapshot| return .{
        .user_agent = snapshot.user_agent,
        .user_agent_metadata = snapshot.user_agent_metadata,
        .accept_language = snapshot.accept_language,
        .extra_headers = snapshot.extra_headers,
        .network_rules = snapshot.network_rules,
    };
    const reader = user_agent_override_reader.get() orelse return .{};
    return switch (request.traversable_for_user_prompts) {
        // A Window client's request reads its Window's tab now; one fetched
        // away from every Window carries its copy (above), or none.
        .traversable => |traversable| if (traversable.window) |window| reader(window) else .{},
        // A worker client's request has no traversable (no-traversable, by
        // spec): it carries its global instead, whose copy of its tab's
        // override the reader answers (RequestClient.user_agent_client).
        else => if (request.user_agent_client) |global| reader(global) else .{},
    };
}

/// Effective emulated network conditions for `request`'s current URL: the
/// first rule whose URL pattern matches it. With no rule installed (no
/// DevTools emulation) nothing is parsed or allocated; a pattern's match
/// takes its temporaries from `allocator`.
///
/// Whatever goes to the network is asked about here, a WebSocket's handshake
/// too (`networkConditionsAt`): these rules are what keeps a browser away from
/// an address (GitHub #1534).
pub fn networkConditionsOf(allocator: Allocator, request: *const InternalRequest) Allocator.Error!NetworkConditions {
    // (A file comes over no network.)
    if (request.is_held_file) return .{};
    return networkConditionsAt(allocator, request, request.currentUrl());
}

/// `networkConditionsOf` with `url` for `request`'s.
pub fn networkConditionsAt(allocator: Allocator, request: *const InternalRequest, url: []const u8) Allocator.Error!NetworkConditions {
    // One that says of no page and of no worker that it is theirs is held to
    // whatever is in force in its browser context (rules_in_force.zig).
    if (isNobodys(request)) return if (request.network) |context| context.rules_in_force.conditionsOf(allocator, url) else .{};
    return internal_request.resolveNetworkConditions(allocator, userAgentOverrideOf(request).network_rules, url);
}

fn isNobodys(request: *const InternalRequest) bool {
    return request.override_snapshot == null and request.user_agent_client == null and request.traversable_for_user_prompts != .traversable;
}

/// What the connection of `request` may be to: Local Network Access 3.1.1's
/// check, but for the address, which the network has once it is connected.
pub fn reachOf(request: *const InternalRequest) error{OutOfMemory}!network.address_space.Reach {
    // Steps 3 and 5: its client's.
    var reach = request.client_reach;
    // Step 4: "If request's target IP address space is not null". It says
    // where the request must go and not that it may: step 4.3 returns null
    // for one that goes there, before the permission of step 5 is asked for,
    // where 2.5 says "If it does belong, then the permission can be checked".
    // Chromium's LocalNetworkAccessChecker::CheckAddressSpace goes on to it.
    reach.named = switch (request.target_address_space orelse .public) {
        .public => .none,
        .local => .local,
        .loopback => .loopback,
    };
    if (reach == network.address_space.Reach.all) return reach;
    // Step 2: a server of request's own origin, which its certificate vouches
    // for, wherever it is.
    if (request.origin == .origin and fetch_metadata.isPotentiallyTrustworthyUrl(request.currentUrl()) and try request.currentUrlIsSameOrigin()) return .all;
    return reach;
}

/// By which way `request` goes: its Browser's for its URL - the proxy, and the
/// TLS options, `verify_peer` and `verify_host` against the system trust store
/// unless the Browser said otherwise - and its Browser's connections.
pub fn routeOf(request: *const InternalRequest) network.Route {
    const context = request.network orelse return .{};
    return context.routeFor(request.currentUrl());
}

/// Fetch "append a request `Origin` header" for `request`: the value to
/// append, or null when it appends none. OWNED.
///
/// The algorithm asserts request's origin is not "client"; a request the
/// user agent made for itself (a script or frame load, which still keeps
/// "client") gets no `Origin`, as before.
///
/// Spec: https://fetch.spec.whatwg.org/#append-a-request-origin-header
pub fn requestOriginHeader(allocator: Allocator, request: *const InternalRequest, policy: internal_request.ReferrerPolicy) !?[]u8 {
    if (request.origin == .client) return null;
    // 2. Let serializedOrigin be the result of byte-serializing a request
    //    origin with request.
    const serialized = try request.serializeOrigin(allocator);
    errdefer allocator.free(serialized);
    // 3. If request's response tainting is "cors" or request's mode is
    //    "websocket" (or "webtransport"), then append it.
    if (request.response_tainting == .cors or request.mode == .websocket) return serialized;
    // 4. Otherwise, if request's method is neither `GET` nor `HEAD`:
    if (std.mem.eql(u8, request.method, "GET") or std.mem.eql(u8, request.method, "HEAD")) {
        allocator.free(serialized);
        return null;
    }
    // 4.1. If request's mode is not "cors", then switch on request's
    //      referrer policy, which may make serializedOrigin `null`.
    if (request.mode != .cors) {
        const hidden = switch (policy) {
            .no_referrer => true,
            // A tuple origin whose scheme is "https", and a current URL
            // whose scheme is not.
            .no_referrer_when_downgrade, .strict_origin, .strict_origin_when_cross_origin => std.ascii.startsWithIgnoreCase(request.origin.origin, "https://") and
                !std.ascii.startsWithIgnoreCase(request.currentUrl(), "https:"),
            .same_origin => !try request.currentUrlIsSameOrigin(),
            else => false,
        };
        if (hidden) {
            allocator.free(serialized);
            return try allocator.dupe(u8, "null");
        }
    }
    // 4.2. Append (`Origin`, serializedOrigin).
    return serialized;
}

/// HTTP-network-or-cache fetch's includeCredentials for `request`:
/// credentials mode "include", or "same-origin" while the response tainting
/// is "basic" (a cross-origin request in "cors" mode sends its cookies only
/// when it asks to). When it is true, step 8.21 sends the request's cookies
/// and HTTP-network fetch step 16 stores the response's (cookies.zig).
pub fn httpNetworkFetchUsesCookies(request: *const InternalRequest) bool {
    // 8.3. Let includeCredentials be true if credentials mode is "include",
    // or "same-origin" while the response tainting is "basic".
    const include = switch (request.credentials_mode) {
        .include => true,
        .same_origin => request.response_tainting == .basic,
        .omit => false,
    };
    // 8.4. "If Cross-Origin-Embedder-Policy allows credentials with request
    // returns false, then set includeCredentials to false."
    return include and coepAllowsCredentials(request);
}

/// Fetch "Cross-Origin-Embedder-Policy allows credentials" for `request`.
/// Its client's embedder policy is the request's policy container clone's;
/// a request no client populated has no client (step 3: true). Only a
/// "no-cors" request of a "credentialless" client is asked anything that
/// allocates; out of memory there omits the credentials - never more than
/// the policy allows.
fn coepAllowsCredentials(request: *const InternalRequest) bool {
    if (request.mode != .no_cors) return true;
    const container = switch (request.policy_container) {
        .client => return true,
        .container => |*c| c,
    };
    if (container.embedderPolicy().value != .credentialless) return true;
    // 1. Assert: request's origin is not "client" (a request still on it
    // was made by the user agent, with no client to restrict).
    const origin: []const u8 = switch (request.origin) {
        .client => return true,
        .origin => |o| o,
    };
    const same_origin_taint = request.redirectTaintIsSameOrigin() catch return false;
    return cross_origin_policies.coepAllowsCredentials(request.allocator, true, container.embedderPolicy().value, origin, request.currentUrl(), same_origin_taint) catch false;
}

/// HTTP-network fetch, once the network has answered with `network_response`
/// (sent at `start_time`): the response it returns.
///
/// A network response that is all there is carries its body. One whose body
/// is still arriving - the response is handed on at its headers, step 20 -
/// has none, and `streamed_body` is the pipe it arrives through, whose
/// ownership passes in.
///
/// Per Fetch spec §4.9:
/// 3. Convert NetworkResponse to InternalResponse
/// 4. Record timing information
pub fn httpNetworkFetchFinish(
    allocator: Allocator,
    params: *FetchParams,
    network_response: *const NetworkResponse,
    start_time: f64,
    streamed_body: ?*BodyPipe,
) HttpFetchError!*InternalResponse {
    const request = params.request;

    // Step 3: Convert NetworkResponse to InternalResponse
    const response = InternalResponse.init(allocator) catch {
        if (streamed_body) |pipe| pipe.release();
        return HttpFetchError.OutOfMemory;
    };
    errdefer response.deinit();

    // The body first, so that from here the response owns the pipe.
    if (streamed_body) |pipe| {
        response.body = @import("../internal/body.zig").Body.fromPipe(allocator, pipe) catch {
            pipe.release();
            return HttpFetchError.OutOfMemory;
        };
    }

    // The response's URL is the request's current URL (main fetch: "set
    // [response's URL list] to a clone of request's URL list"). Fetch follows
    // redirects itself - the network is told not to - so the network's
    // `final_url` is only its own re-serialization of the same URL, and
    // curl's drops an empty query: a frame at `blank.html?` read its
    // location as `blank.html`.
    response.addUrl(request.currentUrl()) catch {
        return HttpFetchError.OutOfMemory;
    };

    // Set status code, and the status message: the status line's
    // reason-phrase (HTTP/1.x; none after).
    response.status = network_response.status;
    // The version it came over (observers: DevTools' Response.protocol).
    response.http_version = network_response.http_version;
    // "Set response's IP address to connection's IP address" (Local Network
    // Access 3.1.1).
    response.address_space = network_response.address_space;
    if (network_response.status_message.len > 0) response.setStatusMessage(network_response.status_message) catch {
        return HttpFetchError.OutOfMemory;
    };

    // Copy headers
    for (network_response.headers) |header| {
        response.header_list.append(header.name, header.value) catch {
            return HttpFetchError.OutOfMemory;
        };
    }
    // Step 18.1.1.1.2-7: "If one or more bytes have been transmitted from
    // response's message body": codings from `Content-Encoding`, filtered,
    // set as the body info's content encoding - a value of the header list
    // alone, so set once, here, for a body handed on whole and for one still
    // arriving alike (the response is handed on at its headers, step 20, and
    // Navigation Timing's entry for a navigation's document is made from it
    // then). Stated deviation: a body with no bytes at all keeps the coding,
    // where the spec leaves the empty string - Crane cannot know at the
    // headers that none will come.
    response.body_info.content_encoding = content_coding.filteredCoding(content_coding.headerFields(response.header_list.entries.items));

    // HTTP-network-or-cache fetch step 13: "Set response's
    // request-includes-credentials to includeCredentials" (the cross-origin
    // resource policy check reads it under a "credentialless" embedder
    // policy).
    response.request_includes_credentials = httpNetworkFetchUsesCookies(request);

    // Step 16: If includeCredentials is true, then the user agent should
    // parse and store response `Set-Cookie` headers given request and
    // response. Every response HTTP-network fetch returns, a redirect's too.
    if (httpNetworkFetchUsesCookies(request)) {
        cookies.storeResponseCookies(allocator, request, &response.header_list) catch {
            return HttpFetchError.OutOfMemory;
        };
    }

    // Clear Site Data 3.2's step 15, after the cookies are stored: "If
    // credentials flag is set, and response's header list contains a header
    // named `Clear-Site-Data`, then execute clear site data for response" -
    // the credentials flag being includeCredentials. Before the response is
    // handed on, by the request's Browser (clear_site_data.zig).
    // (A stored response's was heard when it came.)
    if (httpNetworkFetchUsesCookies(request) and response.header_list.contains(clear_site_data.header_name) and network_response.cache_state == .empty) {
        clear_site_data.clearSiteDataForResponse(allocator, request, &response.header_list) catch return HttpFetchError.OutOfMemory;
    }

    // Set body if present
    if (network_response.body) |body_bytes| {
        const body = @import("../internal/body.zig").Body.fromBytes(allocator, body_bytes) catch {
            return HttpFetchError.OutOfMemory;
        };
        response.body = body;
        // (The body info's content encoding was set from the header list
        // above, step 18.1.1.1.7.)
    }
    // A body handed over whole: 18.1.1.1.8's encoded size is what arrived,
    // as the network counted it before undoing the content codings
    // (content_coding.zig), and 18.1.1.1.10's decoded size what it decoded
    // to. (A streamed body's are counted as it arrives: AsyncFetch.)
    if (network_response.body != null or network_response.encoded_body_size != null) {
        const decoded: u64 = if (network_response.body) |b| b.len else 0;
        response.body_info.encoded_size = network_response.encoded_body_size orelse decoded;
        response.body_info.decoded_size = decoded;
    }

    // Step 4: Record timing information - the network's own measurements,
    // each in milliseconds from when it took the request (`start_time`):
    // "record connection timing info" for the connection it used (a reused
    // one took no time to obtain), the final network-request start time
    // (the request was ready to go) and the final network-response start
    // time (its first byte).
    // The network's measurements count from when its transfer started:
    // after any wait for one of the destination's connection slots - Fetch
    // "obtain a connection" step 4.1 sets the domain lookup start time when
    // the lookup starts, so the wait falls between fetchStart and
    // domainLookupStart, where browsers show a stalled request.
    const end_time = getCurrentTimeMs();
    const transfer_start = start_time + network_response.queue_wait_ms;
    params.timing_info.final_connection_timing_info = connectionTimingInfo(request, network_response, transfer_start, params.timing_info.post_redirect_start_time);
    params.timing_info.final_network_request_start_time = transfer_start + network_response.pretransfer_time_ms;
    params.timing_info.final_network_response_start_time = transfer_start + network_response.time_to_first_byte_ms;
    // HTTP-network fetch's response loop ("While true" steps 1 and 5.1): the
    // first 1xx interim response's arrival is the first interim
    // network-response start time (Resource Timing's
    // firstInterimResponseStart, which Chrome, Firefox and Safari report:
    // resource-timing/interim-response-times.html at wpt.fyi 2358bd4835);
    // 0 when none came.
    if (network_response.first_interim_response_us != 0) {
        params.timing_info.first_interim_network_response_start_time = transfer_start + @as(f64, @floatFromInt(network_response.first_interim_response_us)) / std.time.us_per_ms;
    }
    params.timing_info.end_time = end_time;

    if (network_response.cache_state != .empty) {
        @branchHint(.unlikely);
        answeredByCache(params, network_response, response);
    }
    return response;
}

/// `response` is one that the HTTP cache of the browser's process gave
/// (network/relay_cache.zig): it is as `httpNetworkOrCacheFetchStart` has one of the
/// cache in this process, whose comments say why.
fn answeredByCache(params: *FetchParams, answer: *const NetworkResponse, response: *InternalResponse) void {
    response.cache_state = answer.cache_state;
    response.http_version = null;
    if (answer.cache_state != .local) return;
    params.timing_info.final_connection_timing_info = @import("../internal/fetch_timing.zig").ConnectionTimingInfo.noConnection(params.timing_info.post_redirect_start_time);
    params.timing_info.final_network_request_start_time = params.timing_info.end_time;
    params.timing_info.final_network_response_start_time = params.timing_info.end_time;
}

/// Fetch "record connection timing info" for the connection that answered
/// `network_response`, from the network's measurements (ms after
/// `start_time`, with their fractions: a loopback connection's phases all
/// fall within one millisecond). HTTP-network fetch step 8.2 clamps a reused
/// connection to this fetch's post-redirect start time, not the later
/// network start.
fn connectionTimingInfo(request: *const InternalRequest, network_response: *const NetworkResponse, start_time: f64, post_redirect_start_time: f64) @import("../internal/fetch_timing.zig").ConnectionTimingInfo {
    const alpn: []const u8 = switch (network_response.http_version) {
        .http_1_0 => "http/1.0",
        .http_1_1 => "http/1.1",
        .http_2 => "h2",
        .http_3 => "h3",
    };
    const secure = std.mem.startsWith(u8, request.currentUrl(), "https:");
    if (network_response.connection_reused) {
        // Fetch "clamp and coarsen connection timing info", step 1: copy
        // the same moment fetchStart will convert. Another clock read can
        // cross a coarsening boundary, even when no connection was made.
        var reused = @import("../internal/fetch_timing.zig").ConnectionTimingInfo.forReusedConnection(post_redirect_start_time);
        // Browsers keep cleartext secureConnectionStart at zero, unlike
        // clamp step 1's unconditional timestamp. Blink:
        // core/timing/performance_resource_timing.cc, secureConnectionStart;
        // WPT resource-timing/connection-reuse.html (Chrome/Firefox pass).
        if (!secure) reused.secure_connection_start_time = 0;
        reused.alpn_negotiated_protocol = alpn;
        return reused;
    }
    const ms = struct {
        fn after(start: f64, offset: f64) f64 {
            return start + offset;
        }
    }.after;
    const lookup_end = ms(start_time, network_response.dns_lookup_time_ms);
    const tcp_end = @max(lookup_end, ms(start_time, network_response.connect_time_ms));
    // connectEnd includes the TLS handshake, which starts when TCP is up.
    const connect_end = if (secure) @max(tcp_end, ms(start_time, network_response.app_connect_time_ms)) else tcp_end;
    return .{
        .domain_lookup_start_time = start_time,
        .domain_lookup_end_time = lookup_end,
        .connection_start_time = lookup_end,
        .connection_end_time = connect_end,
        .secure_connection_start_time = if (secure) tcp_end else 0,
        .alpn_negotiated_protocol = alpn,
    };
}

/// Build a NetworkRequest from an InternalRequest, with `added` after its own
/// headers - their values owned, and the NetworkRequest's once this returns
/// (on error, still the caller's).
pub fn buildNetworkRequest(allocator: Allocator, request: *InternalRequest, added: []const NetworkRequest.Header) !NetworkRequest {
    // URL credentials belong to Fetch's Authorization step, never curl.
    const stripped_url = try withoutUserinfo(allocator, request.currentUrl());
    errdefer if (stripped_url) |url| allocator.free(url);
    const header_entries = request.header_list.iterator();

    // Fetch header-list "append" keeps the first spelling; "get" joins
    // values in list order. All three browsers send one combined field,
    // rather than the lowercase Headers iterator view or separate lines.
    // https://wpt.fyi/results/fetch/api/basic/request-headers-case.any.html?sha=df642c4142
    var header_count: usize = 0;
    var combined_count: usize = 0;
    for (header_entries, 0..) |header, i| {
        if (std.ascii.eqlIgnoreCase(header.name, "set-cookie")) {
            // Set-Cookie is the header-list exception to combining values.
            header_count += 1;
            continue;
        }
        if (hasHeaderName(header_entries[0..i], header.name)) continue;
        header_count += 1;
        if (hasHeaderName(header_entries[i + 1 ..], header.name)) combined_count += 1;
    }

    // Allocate headers array
    const headers = try allocator.alloc(NetworkRequest.Header, header_count + added.len);
    errdefer allocator.free(headers);
    const original_owned = added.len + @intFromBool(stripped_url != null);
    const owned_values = try allocator.alloc([]const u8, original_owned + combined_count);
    errdefer allocator.free(owned_values);
    for (added, 0..) |header, i| owned_values[i] = header.value;
    if (stripped_url) |url| owned_values[added.len] = url;
    var combined_done: usize = 0;
    errdefer for (owned_values[original_owned..][0..combined_done]) |value| allocator.free(value);

    var next: usize = 0;
    for (header_entries, 0..) |header, i| {
        var value = header.value;
        if (!std.ascii.eqlIgnoreCase(header.name, "set-cookie")) {
            if (hasHeaderName(header_entries[0..i], header.name)) continue;
            if (hasHeaderName(header_entries[i + 1 ..], header.name)) {
                value = (try request.header_list.get(allocator, header.name)).?;
                owned_values[original_owned + combined_done] = value;
                combined_done += 1;
            }
        }
        headers[next] = .{ .name = header.name, .value = value };
        next += 1;
    }
    for (added, 0..) |header, i| headers[next + i] = header;
    // Chrome's wire order (queue 247): only the request handed to the
    // network moves; the header list keeps Fetch's.
    try network.wire_order.orderKnown(if (request.network) |context| &context.wire_orders else null, allocator, NetworkRequest.Header, headers, .{
        .initiator = wireInitiator(request),
        .list_len = next,
        .accept_by_fetch = request.accept_by_fetch,
        .accept_language_by_fetch = request.accept_language_by_fetch,
    });

    // Get body bytes if present
    const body: ?[]const u8 = if (request.body) |b| switch (b) {
        .bytes => |bytes| bytes,
        .body => |body_obj| body_obj.getBytes(),
    } else null;

    return NetworkRequest{
        .url = stripped_url orelse request.currentUrl(),
        .method = request.method,
        .headers = headers,
        .body = body,
        // HTTP/2 where TLS negotiates it, HTTP/1.1 otherwise.
        .http_version = .http_2,
        // Its internal priority (Fetch "fetch" step 15), on the wire.
        .priority = if (request.internal_priority) |p| .{ .urgency = p.urgency, .incremental = p.incremental } else null,
        .reach = try reachOf(request),
        // A navigation's: its news is handled between tasks (GH #220).
        .navigation = request.mode == .navigate,
        // Firefox's urgent start, past its destination's six connections:
        // a top-level navigation's (GH #523) and a request made while its
        // client handled user input (GH #560; `urgentStart`).
        .urgent_start = urgentStart(request),
        .keepalive = request.keepalive,
        // How long it may take to be connected, a navigation's too.
        .connect_timeout_ms = network.backend.connect_cap_ms,
        .timeout_ms = 0, // No timeout by default
        .follow_redirects = false, // WHATWG Fetch handles redirects
        .max_redirects = 20,
        // HTTP-network fetch: "Let networkPartitionKey be the result of
        // determining the network partition key given request", then
        // "obtain a connection, given networkPartitionKey, request's URL,
        // includeCredentials" - the connections the request may go out on
        // are its key's and its credentials' alone (GH #611).
        .connection_key = .{
            .partition = request.network_partition_key,
            .credentials = httpNetworkFetchUsesCookies(request),
        },
        .verbose = false,
        .owned_values = owned_values,
        .cookies = if (httpNetworkFetchUsesCookies(request)) cookies.factsFor(request) else null,
        .cookie_given = has(clientHeaders(request), "Cookie"),
        .instead_of = if (request.put_off) |its| its.id else 0,
    };
}

fn hasHeaderName(headers: []const @import("../internal/header_list.zig").Header, name: []const u8) bool {
    for (headers) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, name)) return true;
    }
    return false;
}

/// The input is a serialized URL; '@' in its authority separates userinfo.
/// No allocation for ordinary requests, and no transport-owned credentials.
fn withoutUserinfo(allocator: Allocator, url: []const u8) !?[]u8 {
    const scheme = std.mem.indexOf(u8, url, "://") orelse return null;
    const rest = url[scheme + 3 ..];
    const authority = rest[0 .. std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len];
    const at = std.mem.lastIndexOfScalar(u8, authority, '@') orelse return null;
    return try std.mem.concat(allocator, u8, &.{ url[0 .. scheme + 3], rest[at + 1 ..] });
}

/// Free allocated NetworkRequest resources.
/// Whether `request`'s transfer takes the urgent connection class
/// (NetworkRequest.urgent_start; network_context.SlotClass.urgent): it may
/// open one of its destination's three spare connections past the six, and
/// waits ahead of the destination's other requests while all nine are busy.
///
/// A top-level navigation's (GH #523, [ruling net8-1]): HTML "create
/// navigation params by fetching" step 3 makes every navigation's request
/// destination "document", and step 10.2 a child navigable's its
/// container's local name ("iframe", "frame", "object", "embed"): those stay
/// within the six, as Gecko's IsUrgentStart counts only TYPE_DOCUMENT loads
/// of a top-level browsing context.
///
/// And a request its client made while handling user input (GH #560,
/// [ruling net10-3]; InternalRequest.urgent_start, set by "populate request
/// from client" from a Window dispatching a trusted user-input event, with
/// its listeners' microtasks and default action, never past a task
/// boundary), but a keepalive one - sendBeacon, a ping, a report: nobody
/// waits for its answer. With a host's six connections held by long polls,
/// event streams or hanging images, a click's fetch otherwise waits for one
/// of them to end. The engines (read 2026-12-18; measured the same day with
/// six fetches to a host held):
/// - Gecko marks such a load UrgentStart: FetchDriver.cpp and
///   XMLHttpRequestMainThread.cpp when UserActivation::IsHandlingUserInput()
///   (dom/base/UserActivation.cpp: sUserInputEventDepth, raised while a
///   trusted key, mouse, pointer or touch start/end event is handled),
///   HTMLImageElement.cpp for an img whose source is set meanwhile; the
///   channel then may open up to network.http.max-urgent-start-excessive-
///   connections-per-host (3) past the six (nsHttpConnectionMgr::
///   AtActiveConnectionLimit) and is raised to PRIORITY_HIGHEST
///   (nsHttpChannel.cpp, NS_HTTP_URGENT_START; FIREFOX_161_0_1_RELEASE).
///   Firefox 161 sent a click's and a keydown's fetch, XHR and image, and a
///   fetch after `await null`, at once; a timer's, a setTimeout(0) from the
///   click's and an iframe form submission's waited.
/// - Chromium holds every request to its socket group's six
///   (client_socket_pool_manager.cc g_max_sockets_per_group;
///   LOAD_IGNORE_LIMITS is a sync load's alone): ResourceRequest::
///   has_user_gesture is carried and never read for limits (159.0.8154.60).
///   Chrome 159 held every case.
/// - WebKit gives CFNetwork one "fast lane" for loads of Medium priority or
///   more (NetworkSessionCocoa.mm _connectionCacheNumFastLanes,
///   _connectionCacheMinimumFastLanePriority; 39f132066f2b) and knows no
///   user input; Safari 27.3 held a keydown's fetch behind six fetches.
/// Crane takes Gecko's model: the load the user (or the agent driving
/// Crane: CDP's Input domain, WebDriver's actions and MCP deliver trusted
/// input) waits for goes first, bounded by the three spares per
/// destination; the narrower depth, not HTML's five-second transient
/// activation, so an agent that clicks every few seconds does not make
/// every load urgent. Every request of the Window's client is marked, not
/// only fetch(), XHR and images: a click's import() or stylesheet is
/// waited for as much. No priority is raised (Gecko's HIGHEST): on HTTP/1.1
/// the urgent queue already serves it first, and the author's `priority`
/// stands. Fetch sets no connection limit ("obtain a connection"), so none
/// of this departs from it.
fn urgentStart(request: *const InternalRequest) bool {
    if (request.mode == .navigate) return request.destination == .document;
    return request.urgent_start and !request.keepalive;
}

pub fn freeNetworkRequest(allocator: Allocator, request: NetworkRequest) void {
    allocator.free(request.headers);
    if (request.preflight) |ask| allocator.free(ask.headers);
    for (request.owned_values) |value| allocator.free(value);
    allocator.free(request.owned_values);
}

/// CORS check result.
pub const CorsCheckResult = enum {
    success,
    failure,
};

/// Fetch "CORS check" for `request` and `response`. What fails it is the
/// request's `refusal`, for the one who watches the request.
///
/// Spec: https://fetch.spec.whatwg.org/#concept-cors-check
pub fn corsCheck(allocator: Allocator, request: *InternalRequest, response: *InternalResponse) !CorsCheckResult {
    // 1. Let origin be the result of getting `Access-Control-Allow-Origin`
    //    from response's header list (every value, combined: two of them are
    //    "a, b", which matches nothing).
    const origin = (try response.header_list.get(allocator, "Access-Control-Allow-Origin")) orelse {
        // 2. If origin is null, then return failure.
        request.refuse(.cors_origin_missing, "");
        return .failure;
    };
    defer allocator.free(origin);
    // 3. If request's credentials mode is not "include" and origin is `*`,
    //    then return success.
    if (request.credentials_mode != .include and std.mem.eql(u8, origin, "*")) return .success;
    // 4. If the result of byte-serializing a request origin with request is
    //    not origin, then return failure.
    const serialized = try request.serializeOrigin(allocator);
    defer allocator.free(serialized);
    if (!std.mem.eql(u8, serialized, origin)) {
        if (std.mem.eql(u8, origin, "*")) request.refuse(.cors_origin_wildcard, "") else request.refuse(try whatIsWrongWith(allocator, origin), origin);
        return .failure;
    }
    // 5. If request's credentials mode is not "include", then return
    //    success.
    if (request.credentials_mode != .include) return .success;
    // 6. Let credentials be the result of getting
    //    `Access-Control-Allow-Credentials` from response's header list.
    const credentials = (try response.header_list.get(allocator, "Access-Control-Allow-Credentials")) orelse {
        request.refuse(.cors_credentials, "");
        return .failure;
    };
    defer allocator.free(credentials);
    // 7. If credentials is `true`, then return success.
    if (std.mem.eql(u8, credentials, "true")) return .success;
    // 8. Return failure.
    request.refuse(.cors_credentials, credentials);
    return .failure;
}

/// Why `origin`, the `Access-Control-Allow-Origin` of an answer, does not name
/// a request's: the reasons that Chromium tells apart (services/network/public/
/// cpp/cors/cors.cc CheckAccess).
fn whatIsWrongWith(allocator: Allocator, origin: []const u8) !Refusal.Rule {
    if (std.mem.findAny(u8, origin, ", ") != null) return .cors_origin_several;
    if (std.mem.eql(u8, origin, "null")) return .cors_origin_other;
    var record = basic_parser.parse(allocator, origin, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .cors_origin_invalid,
    };
    record.deinit();
    return .cors_origin_other;
}

/// Check if response is a network error.
fn isNetworkError(response: *InternalResponse) bool {
    return response.response_type == .@"error" or response.status == 0;
}

/// Get current time in milliseconds (DOMHighResTimeStamp format).
/// HR-Time's "unsafe shared current time", in milliseconds: the monotonic
/// clock every global's time origin is a moment of, so a fetch timing info's
/// times convert to any global's relative time (Resource Timing "convert
/// fetch timestamp", which coarsens them). It was the wall clock's whole
/// seconds times 1000 - a second's resolution, and on a clock NTP can step.
pub fn getCurrentTimeMs() f64 {
    return @as(f64, @floatFromInt(clock.monotonicNanos())) / std.time.ns_per_ms;
}

// =============================================================================
// CORS-preflight fetch
// =============================================================================

/// HTTP fetch step 4.1's condition, given makeCORSPreflight: does `request`
/// need a CORS-preflight fetch first? Each required method/header needs an
/// unexpired entry for this partition, requesting origin and URL.
pub fn corsPreflightNeeded(allocator: Allocator, request: *const InternalRequest) !bool {
    const method: ?[]const u8 = if (request.use_cors_preflight or !isCorsSafelistedMethod(request.method)) request.method else null;
    const unsafe_names = try request.corsUnsafeHeaderNames(allocator);
    defer freeNames(allocator, unsafe_names);
    if (method == null and unsafe_names.len == 0) return false;
    const context = request.network orelse return true;
    // No captured top-level site: never share a stand-in partition (D3).
    const partition = request.network_partition_key orelse return true;
    if (context.preflight_cache.count() == 0) return true;
    const origin = try request.serializeOrigin(allocator);
    defer allocator.free(origin);
    return !context.preflight_cache.allows(.{
        .network_partition_key = partition,
        .origin = origin,
        .url = withoutFragment(request.currentUrl()),
    }, @intFromFloat(getCurrentTimeMs()), request.credentials_mode == .include, method, unsafe_names);
}

fn withoutFragment(url: []const u8) []const u8 {
    return url[0 .. std.mem.indexOfScalar(u8, url, '#') orelse url.len];
}

/// CORS-preflight fetch, steps 1-6 up to the network: the preflight request,
/// for the network to answer. `corsPreflightFetchFinish` takes the answer.
///
/// Spec: https://fetch.spec.whatwg.org/#cors-preflight-fetch-0
pub fn corsPreflightFetchStart(allocator: Allocator, request: *InternalRequest) HttpFetchError!NetworkRequest {
    if (request.network) |context| request.preflight_clearings = context.preflight_cache.clearings.load(.acquire);
    return buildPreflightRequest(allocator, request) catch HttpFetchError.OutOfMemory;
}

fn buildPreflightRequest(allocator: Allocator, request: *InternalRequest) !NetworkRequest {
    // 1. preflight: method `OPTIONS`, request's URL list, origin and
    //    referrer; mode "cors" and response tainting "cors" - so its
    //    `Origin` header is request's origin, byte-serialized (step 8.12 of
    //    the HTTP-network-or-cache fetch step 6 runs).
    var owned: std.ArrayListUnmanaged([]const u8) = .empty;
    errdefer {
        for (owned.items) |value| allocator.free(value);
        owned.deinit(allocator);
    }
    var headers: std.ArrayListUnmanaged(NetworkRequest.Header) = .empty;
    errdefer headers.deinit(allocator);
    const stripped_url = try withoutUserinfo(allocator, request.currentUrl());
    if (stripped_url) |url| owned.append(allocator, url) catch |err| {
        allocator.free(url);
        return err;
    };

    // 2. Append (`Accept`, `*/*`).
    try headers.append(allocator, .{ .name = "Accept", .value = "*/*" });
    // 3. Append (`Access-Control-Request-Method`, request's method).
    try headers.append(allocator, .{ .name = "Access-Control-Request-Method", .value = request.method });
    // 4-5. The CORS-unsafe request-header names with request's header list,
    //      if any, separated by `,` - not combined: no 0x20 after 0x2C.
    const unsafe_names = try request.corsUnsafeHeaderNames(allocator);
    defer freeNames(allocator, unsafe_names);
    if (unsafe_names.len > 0) {
        const value = try std.mem.join(allocator, ",", unsafe_names);
        owned.append(allocator, value) catch |err| {
            allocator.free(value);
            return err;
        };
        try headers.append(allocator, .{ .name = "Access-Control-Request-Headers", .value = value });
    }
    // The preflight's referrer is request's (which main fetch step 9 has
    // determined): HTTP-network-or-cache fetch 8.11 sends it as `Referer`.
    if (request.referrer == .url) {
        const referer = try allocator.dupe(u8, request.referrer.url);
        owned.append(allocator, referer) catch |err| {
            allocator.free(referer);
            return err;
        };
        try headers.append(allocator, .{ .name = "Referer", .value = referer });
    }
    if (request.origin != .client) {
        const origin = try request.serializeOrigin(allocator);
        owned.append(allocator, origin) catch |err| {
            allocator.free(origin);
            return err;
        };
        try headers.append(allocator, .{ .name = "Origin", .value = origin });
    }
    // 8.13 runs for the preflight too (Fetch Metadata 3): its mode is
    // "cors"; its destination, origin and URL list are request's. The
    // values are static strings.
    const trustworthy = fetch_metadata.isPotentiallyTrustworthyUrl(request.currentUrl());
    var preflight_input = fetch_metadata.Input.of(request);
    preflight_input.mode = .cors;
    preflight_input.trustworthy = trustworthy;
    if (try fetch_metadata.headersFor(allocator, preflight_input)) |metadata| {
        try headers.append(allocator, .{ .name = "Sec-Fetch-Dest", .value = metadata.dest });
        try headers.append(allocator, .{ .name = "Sec-Fetch-Mode", .value = metadata.mode });
        try headers.append(allocator, .{ .name = "Sec-Fetch-Site", .value = metadata.site });
    }
    // "For all HTTP requests" (Global Privacy Control 3.1), as in Firefox 162; Chrome 160's has none.
    if (saysPrivacyControl(request)) try headers.append(allocator, .{ .name = privacy_control_name, .value = "1" });
    // 8.15 runs for the preflight too: its header list has no User-Agent.
    try headers.append(allocator, .{ .name = "User-Agent", .value = userAgentOf(request) });
    // And 8.20's browser-selected headers ([ruling net2-8] c): Connection, as
    // for every HTTP/1.1 request, and Accept-Encoding and Accept-Language,
    // which Chrome 157, Firefox 161 and Safari 27 all send on a preflight
    // (Safari "gzip, deflate"; wpt-results/lanes/net2/probes/headers-247,
    // out/*-p-plain.jsonl). Fetch's own Accept-Language step is "fetch"'s,
    // which a preflight skips; 8.20 lets the user agent add it per HTTP.
    try headers.append(allocator, .{ .name = "Connection", .value = "keep-alive" });
    try headers.append(allocator, .{ .name = "Accept-Encoding", .value = content_coding.acceptEncoding(trustworthy) });
    if (try @import("fetch_job.zig").defaultAcceptLanguage(allocator, userAgentOverrideOf(request).accept_language)) |language| {
        owned.append(allocator, language) catch |err| {
            allocator.free(language);
            return err;
        };
        try headers.append(allocator, .{ .name = "Accept-Language", .value = language });
    }
    // Chrome's wire order for a preflight (network/wire_order.zig).
    try network.wire_order.order(allocator, NetworkRequest.Header, headers.items, .{ .initiator = .preflight, .list_len = 0 });

    const header_slice = try headers.toOwnedSlice(allocator);
    errdefer allocator.free(header_slice);
    // What one has allowed is remembered in the browser's process, if this is a page's: it
    // reads there what `corsPreflightNeeded` and `corsPreflightFetchFinish` read here.
    var preflight_ask: ?NetworkRequest.PreflightAsk = null;
    if (request.network) |context| if (context.channel != null) if (request.network_partition_key) |partition| {
        const origin = try request.serializeOrigin(allocator);
        owned.append(allocator, origin) catch |err| {
            allocator.free(origin);
            return err;
        };
        const given = request.header_list.iterator();
        const copy = try allocator.alloc(NetworkRequest.Header, given.len);
        for (given, copy) |header, *to| to.* = .{ .name = header.name, .value = header.value };
        preflight_ask = .{
            .partition = partition,
            .origin = origin,
            .method = request.method,
            .headers = copy,
            .includes_credentials = request.credentials_mode == .include,
            .is_always_needed = request.use_cors_preflight,
        };
    };
    errdefer if (preflight_ask) |ask| allocator.free(ask.headers);
    const owned_values = try owned.toOwnedSlice(allocator);
    errdefer {
        for (owned_values) |value| allocator.free(value);
        allocator.free(owned_values);
    }
    const net_cond = try networkConditionsOf(allocator, request);
    return .{
        .url = stripped_url orelse request.currentUrl(),
        .method = "OPTIONS",
        .headers = header_slice,
        .body = null,
        .http_version = .http_2,
        // The request's urgency; incremental, net's default - Chrome's
        // PreflightController::CreatePreflightRequest copies the priority
        // alone (services/network/cors/preflight_controller.cc).
        .priority = if (request.internal_priority) |p| .{ .urgency = p.urgency, .incremental = true } else null,
        // And goes nowhere that the request may not.
        .reach = try reachOf(request),
        // The request's connection class: its preflight is its first round
        // trip, and an urgent request's waits no more than it would.
        .urgent_start = urgentStart(request),
        .follow_redirects = false,
        // The preflight's connection key: the ORIGINAL request's network
        // partition key, and no credentials ([ruling net11-3]; GH #611).
        // CORS-preflight fetch step 1 makes `preflight` a new request with
        // no client and no reserved client, so "determine the network
        // partition key" given it is null (step 3): read literally, every
        // top-level site's preflights to a host would share one pool, a
        // channel that links them - while the CORS-preflight cache keys its
        // entries by the original request's key. Its includeCredentials is
        // false as the spec says (mode "cors", tainting "cors", credentials
        // mode "same-origin"). The browsers do the same: Chromium's
        // preflight carries the request's IsolationInfo, and so its
        // NetworkAnonymizationKey, with credentials mode omit (services/
        // network/cors/preflight_controller.cc CreatePreflightRequest,
        // 7c3f6fb5ae); Gecko clones the original channel's load info, its
        // partitioned origin attributes, and makes it LOAD_ANONYMOUS
        // (netwerk/protocol/http/nsCORSListenerProxy.cpp
        // nsCORSListenerProxy::StartCORSPreflight, 2161b67e58); Safari 27.3
        // passes the preflighted subtests of fetch/connection-pool/
        // network-partition-key.html, whose server checks each OPTIONS
        // request's connection (wpt.fyi 2026-12-18, 378208ebc4). Filed as
        // whatwg/fetch#1989; recorded in docs/deviations.md.
        .connection_key = .{ .partition = request.network_partition_key, .credentials = false },
        .emulated_latency_ms = net_cond.latency_ms,
        .max_recv_speed_bps = net_cond.download_bps,
        .max_send_speed_bps = net_cond.upload_bps,
        .owned_values = owned_values,
        .offline = net_cond.offline,
        .nobodys = isNobodys(request),
        .preflight = preflight_ask,
    };
}

/// The CORS-preflight request that `sent` is, of `request`, for whoever watches
/// the Browser's requests: the one that CORS-preflight fetch step 1 makes, with
/// the header list that steps 2 to 5 give it. Its `Origin` and its
/// `Sec-Fetch-Mode` stand there too, as Chrome's network service sets them with
/// the rest (services/network/cors/preflight_controller.cc
/// CreatePreflightRequest; BSD-3, reproduced, not copied). OWNED.
pub fn preflightRequest(allocator: Allocator, request: *const InternalRequest, sent: *const NetworkRequest) !*InternalRequest {
    const preflight = try InternalRequest.init(allocator, request.currentUrl());
    errdefer preflight.deinit();
    try preflight.setMethod(sent.method);
    preflight.preflight_of = request.request_id;
    preflight.initiator = request.initiator;
    preflight.initiator_type = request.initiator_type;
    preflight.destination = request.destination;
    preflight.mode = .cors;
    preflight.response_tainting = .cors;
    preflight.referrer_policy = request.referrer_policy;
    if (request.referrer == .url) try preflight.setReferrerUrl(request.referrer.url);
    if (request.origin == .origin) try preflight.setOrigin(request.origin.origin);
    // Whose it is: read as it begins (FetchJob.observePreflight).
    preflight.network = request.network;
    preflight.traversable_for_user_prompts = request.traversable_for_user_prompts;
    preflight.user_agent_client = request.user_agent_client;
    for (sent.headers) |header| for ([_][]const u8{ "Accept", "Access-Control-Request-Method", "Access-Control-Request-Headers", "Origin", "Sec-Fetch-Mode" }) |own| {
        if (std.ascii.eqlIgnoreCase(header.name, own)) try preflight.header_list.append(header.name, header.value);
    };
    return preflight;
}

/// The network's answer to `preflight`, for whoever watches the Browser's
/// requests. OWNED.
pub fn preflightResponse(allocator: Allocator, preflight: *const InternalRequest, answer: *const NetworkResponse) !*InternalResponse {
    const response = try InternalResponse.init(allocator);
    errdefer response.deinit();
    response.status = answer.status;
    response.http_version = answer.http_version;
    try response.setStatusMessage(answer.status_message);
    try response.addUrl(preflight.currentUrl());
    for (answer.headers) |header| try response.header_list.append(header.name, header.value);
    return response;
}

/// CORS-preflight fetch step 7, once the network answered the preflight
/// with `network_response`: whether it lets `request` go - false is step 8's
/// network error. Main fetch clears the cache for any failed CORS preflight.
pub fn corsPreflightFetchFinish(allocator: Allocator, request: *InternalRequest, network_response: *const NetworkResponse) HttpFetchError!bool {
    // The browser's process remembers that one has let it go (network/relayed.zig).
    if (network_response.cache_state == .local) return true;
    return preflightAllows(allocator, request, network_response) catch HttpFetchError.OutOfMemory;
}

/// Main fetch 12's CORS-with-preflight branch: clear this request's entries.
pub fn clearPreflightEntries(allocator: Allocator, request: *const InternalRequest) !void {
    const context = request.network orelse return;
    const partition = request.network_partition_key orelse return;
    if (context.preflight_cache.count() == 0 and context.channel == null) return;
    const origin = try request.serializeOrigin(allocator);
    defer allocator.free(origin);
    if (context.channel) |channel| {
        const stripped_url = try withoutUserinfo(allocator, request.currentUrl());
        defer if (stripped_url) |url| allocator.free(url);
        channel.forgetPreflight(partition, origin, withoutFragment(stripped_url orelse request.currentUrl()));
    }
    context.preflight_cache.clear(.{ .network_partition_key = partition, .origin = origin, .url = withoutFragment(request.currentUrl()) });
}

fn preflightAllows(allocator: Allocator, request: *InternalRequest, network_response: *const NetworkResponse) !bool {
    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    response.status = network_response.status;
    for (network_response.headers) |header| try response.header_list.append(header.name, header.value);

    // 7. If a CORS check for request (not preflight: request's credentials
    //    mode is the one that counts) and response returns success and
    //    response's status is an ok status:
    //    (A redirect is no ok status, and what is wrong with the answer
    //    before what its headers say.)
    if (internal_response.isRedirectStatus(response.status)) {
        request.refuse(.cors_preflight_redirect, "");
        return false;
    }
    if (try corsCheck(allocator, request, response) == .failure) {
        request.refusal.?.at_preflight = true;
        return false;
    }
    if (!internal_response.isOkStatus(response.status)) {
        request.refuse(.cors_preflight_status, "");
        return false;
    }

    // 1-3. methods and headerNames: the `Access-Control-Allow-Methods` and
    //      `Access-Control-Allow-Headers` values; failure is a network error.
    const listed_methods = tokenList(allocator, response, "Access-Control-Allow-Methods") catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotATokenList => {
            request.refuse(.cors_methods_invalid, "");
            return false;
        },
    };
    const methods_null = listed_methods == null;
    var methods = listed_methods orelse TokenList{};
    defer methods.deinit(allocator);
    var header_names = (tokenList(allocator, response, "Access-Control-Allow-Headers") catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotATokenList => {
            request.refuse(.cors_headers_invalid, "");
            return false;
        },
    }) orelse TokenList{};
    defer header_names.deinit(allocator);

    // 4. If methods is null and request's use-CORS-preflight flag is set,
    //    methods is « request's method ».
    const method_listed = if (methods_null and request.use_cors_preflight) true else methods.containsExact(request.method);

    const include = request.credentials_mode == .include;
    // 5. If request's method is not in methods, is not a CORS-safelisted
    //    method, and request's credentials mode is "include" or methods does
    //    not contain `*`: a network error.
    if (!method_listed and !isCorsSafelistedMethod(request.method) and (include or !methods.containsExact("*"))) {
        request.refuse(.cors_method, request.method);
        return false;
    }

    // 6. A CORS non-wildcard request-header name (`Authorization`) in
    //    request's header list must be in headerNames, `*` or not.
    for (request.header_list.entries.items) |header| {
        if (validation.isCORSNonWildcardRequestHeaderName(header.name) and !header_names.containsIgnoreCase(header.name)) {
            const lowercased = try std.ascii.allocLowerString(allocator, header.name);
            defer allocator.free(lowercased);
            request.refuse(.cors_header, lowercased);
            return false;
        }
    }

    // 7. Each CORS-unsafe request-header name must be in headerNames, or
    //    headerNames contain `*` and request's credentials mode not be
    //    "include".
    const unsafe_names = try request.corsUnsafeHeaderNames(allocator);
    defer freeNames(allocator, unsafe_names);
    for (unsafe_names) |name| {
        if (!header_names.containsIgnoreCase(name) and (include or !header_names.containsExact("*"))) {
            request.refuse(.cors_header, name);
            return false;
        }
    }

    // 8-15. Cache the permissions, each with its own monotonic expiry - but
    // those that were asked for before the cache was cleared (GitHub #1214).
    // (The browser's process keeps those of a server for every page: relayed.zig. What a
    // client answered in its place is for this page alone, and it is not told of that.)
    if (request.network) |context| if (request.network_partition_key) |partition| if ((context.channel == null or network_response.is_clients) and context.preflight_cache.clearings.load(.acquire) == request.preflight_clearings) {
        const origin = try request.serializeOrigin(allocator);
        defer allocator.free(origin);
        const age_value = try response.header_list.get(allocator, "Access-Control-Max-Age");
        defer if (age_value) |value| allocator.free(value);
        const age: ?u64 = if (age_value) |value| blk: {
            // Chrome 154 and WebKit accept signed i64, expire negative
            // values, and fall back to 5 s for invalid/overflowing values
            // (codex-xhr D12; Gecko rejects signs).
            if (value.len == 0) break :blk null;
            const digits = if (value[0] == '+' or value[0] == '-') value[1..] else value;
            if (digits.len == 0) break :blk null;
            for (digits) |c| if (!std.ascii.isDigit(c)) break :blk null;
            const parsed = std.fmt.parseInt(i64, value, 10) catch break :blk null;
            break :blk if (parsed < 0) 0 else @intCast(parsed);
        } else null;
        const fallback = [_][]const u8{request.method};
        const cache_methods = if (methods_null and request.use_cors_preflight) &fallback else methods.items.items;
        // Cache allocation failure can only cause another preflight.
        context.preflight_cache.store(.{
            .network_partition_key = partition,
            .origin = origin,
            .url = withoutFragment(request.currentUrl()),
        }, @intFromFloat(getCurrentTimeMs()), age, cache_methods, header_names.items.items, include) catch {};
    };
    return true;
}

/// A header's list of tokens (Fetch "extracting header list values" for a
/// #method or #field-name header): slices of `combined`, which it owns.
const TokenList = struct {
    combined: []const u8 = "",
    items: std.ArrayListUnmanaged([]const u8) = .empty,

    fn deinit(self: *TokenList, allocator: Allocator) void {
        self.items.deinit(allocator);
        allocator.free(self.combined);
    }

    fn containsExact(self: *const TokenList, value: []const u8) bool {
        for (self.items.items) |item| if (std.mem.eql(u8, item, value)) return true;
        return false;
    }

    fn containsIgnoreCase(self: *const TokenList, value: []const u8) bool {
        for (self.items.items) |item| if (std.ascii.eqlIgnoreCase(item, value)) return true;
        return false;
    }
};

/// `name`'s values in `response`'s header list as a token list: null when
/// there is no such header, error.NotATokenList for the spec's failure.
fn tokenList(allocator: Allocator, response: *InternalResponse, name: []const u8) error{ OutOfMemory, NotATokenList }!?TokenList {
    const combined = (try response.header_list.get(allocator, name)) orelse return null;
    var list: TokenList = .{ .combined = combined };
    errdefer list.deinit(allocator);
    var it = std.mem.splitScalar(u8, combined, ',');
    while (it.next()) |raw| {
        const item = std.mem.trim(u8, raw, " \t");
        if (item.len == 0) continue;
        if (!validation.isValidHeaderName(item)) return error.NotATokenList;
        try list.items.append(allocator, item);
    }
    return list;
}

fn freeNames(allocator: Allocator, names: []const []const u8) void {
    for (names) |name| allocator.free(name);
    allocator.free(names);
}

/// A CORS-safelisted method: `GET`, `HEAD` or `POST`.
fn isCorsSafelistedMethod(method: []const u8) bool {
    return std.mem.eql(u8, method, "GET") or std.mem.eql(u8, method, "HEAD") or std.mem.eql(u8, method, "POST");
}

// =============================================================================
// Tests
// =============================================================================

test "corsCheck - wildcard origin without credentials" {
    const allocator = std.testing.allocator;

    const request = try InternalRequest.init(allocator, "https://example.com");
    defer request.deinit();
    try request.setOrigin("https://other.com");
    request.credentials_mode = .omit;

    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    try response.header_list.append("Access-Control-Allow-Origin", "*");

    try std.testing.expectEqual(CorsCheckResult.success, try corsCheck(allocator, request, response));
}

test "corsCheck - wildcard origin with credentials fails" {
    const allocator = std.testing.allocator;

    const request = try InternalRequest.init(allocator, "https://example.com");
    defer request.deinit();
    try request.setOrigin("https://other.com");
    request.credentials_mode = .include;

    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    try response.header_list.append("Access-Control-Allow-Origin", "*");

    try std.testing.expectEqual(CorsCheckResult.failure, try corsCheck(allocator, request, response));
}

test "corsCheck - matching origin" {
    const allocator = std.testing.allocator;

    const request = try InternalRequest.init(allocator, "https://example.com");
    defer request.deinit();
    try request.setOrigin("https://example.com");
    request.credentials_mode = .omit;

    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    try response.header_list.append("Access-Control-Allow-Origin", "https://example.com");

    try std.testing.expectEqual(CorsCheckResult.success, try corsCheck(allocator, request, response));
}

test "corsCheck - non-matching origin" {
    const allocator = std.testing.allocator;

    const request = try InternalRequest.init(allocator, "https://example.com");
    defer request.deinit();
    try request.setOrigin("https://other.com");
    request.credentials_mode = .omit;

    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    try response.header_list.append("Access-Control-Allow-Origin", "https://example.com");

    try std.testing.expectEqual(CorsCheckResult.failure, try corsCheck(allocator, request, response));
}

test "corsCheck - credentials with allow-credentials header" {
    const allocator = std.testing.allocator;

    const request = try InternalRequest.init(allocator, "https://example.com");
    defer request.deinit();
    try request.setOrigin("https://example.com");
    request.credentials_mode = .include;

    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    try response.header_list.append("Access-Control-Allow-Origin", "https://example.com");
    try response.header_list.append("Access-Control-Allow-Credentials", "true");

    try std.testing.expectEqual(CorsCheckResult.success, try corsCheck(allocator, request, response));
}

test "corsCheck - missing allow-origin header" {
    const allocator = std.testing.allocator;

    const request = try InternalRequest.init(allocator, "https://example.com");
    defer request.deinit();
    try request.setOrigin("https://example.com");

    const response = try InternalResponse.init(allocator);
    defer response.deinit();

    try std.testing.expectEqual(CorsCheckResult.failure, try corsCheck(allocator, request, response));
}

test "corsCheck - every Access-Control-Allow-Origin is one value, and credentials must be exactly true" {
    const allocator = std.testing.allocator;

    const request = try InternalRequest.init(allocator, "https://example.com");
    defer request.deinit();
    try request.setOrigin("https://other.com");
    request.credentials_mode = .include;

    const two = try InternalResponse.init(allocator);
    defer two.deinit();
    try two.header_list.append("Access-Control-Allow-Origin", "https://other.com");
    try two.header_list.append("Access-Control-Allow-Origin", "https://other.com");
    try two.header_list.append("Access-Control-Allow-Credentials", "true");
    try std.testing.expectEqual(CorsCheckResult.failure, try corsCheck(allocator, request, two));

    const upper = try InternalResponse.init(allocator);
    defer upper.deinit();
    try upper.header_list.append("Access-Control-Allow-Origin", "https://other.com");
    try upper.header_list.append("Access-Control-Allow-Credentials", "TRUE");
    try std.testing.expectEqual(CorsCheckResult.failure, try corsCheck(allocator, request, upper));
}

test "corsCheck - after a redirect elsewhere the request origin is null" {
    const allocator = std.testing.allocator;

    const request = try InternalRequest.init(allocator, "http://a.test/");
    defer request.deinit();
    try request.setOrigin("http://a.test");
    try request.addUrl("http://b.test/");
    try request.addUrl("http://c.test/");

    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    try response.header_list.append("Access-Control-Allow-Origin", "http://a.test");
    try std.testing.expectEqual(CorsCheckResult.failure, try corsCheck(allocator, request, response));

    const nulled = try InternalResponse.init(allocator);
    defer nulled.deinit();
    try nulled.header_list.append("Access-Control-Allow-Origin", "null");
    try std.testing.expectEqual(CorsCheckResult.success, try corsCheck(allocator, request, nulled));
}

test "isNetworkError" {
    const allocator = std.testing.allocator;

    const error_response = try internal_response.networkError(allocator);
    defer error_response.deinit();
    try std.testing.expect(isNetworkError(error_response));

    const ok_response = try InternalResponse.init(allocator);
    defer ok_response.deinit();
    ok_response.status = 200;
    try std.testing.expect(!isNetworkError(ok_response));
}

test "redirectBecomesGet - HTTP-redirect fetch step 12" {
    try std.testing.expect(redirectBecomesGet(301, "POST"));
    try std.testing.expect(redirectBecomesGet(302, "POST"));
    try std.testing.expect(!redirectBecomesGet(302, "PUT"));
    try std.testing.expect(redirectBecomesGet(303, "PUT"));
    try std.testing.expect(redirectBecomesGet(303, "POST"));
    try std.testing.expect(!redirectBecomesGet(303, "GET"));
    try std.testing.expect(!redirectBecomesGet(303, "HEAD"));
    try std.testing.expect(!redirectBecomesGet(307, "POST"));
    try std.testing.expect(!redirectBecomesGet(308, "POST"));
}

test "sameHttpOrigin - scheme, host and port, ignoring userinfo and path" {
    try std.testing.expect(sameHttpOrigin("http://a.test/x", "http://a.test/y?z#w"));
    try std.testing.expect(sameHttpOrigin("http://u:p@a.test:81/x", "http://a.test:81/"));
    try std.testing.expect(!sameHttpOrigin("http://a.test/", "https://a.test/"));
    try std.testing.expect(!sameHttpOrigin("http://a.test/", "http://b.test/"));
    try std.testing.expect(!sameHttpOrigin("http://a.test:81/", "http://a.test/"));
}

test "locationUrl - relative, absolute, missing, duplicated, and the inherited fragment" {
    const allocator = std.testing.allocator;

    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    response.status = 302;
    try response.addUrl("http://a.test/dir/page?q");

    // No Location: null (step 4 of HTTP-redirect fetch returns the response).
    try std.testing.expect((try locationUrl(allocator, response, "http://a.test/dir/page")) == null);

    // Path-relative, resolved against the RESPONSE's URL, and given the
    // request's fragment because it has none of its own.
    try response.header_list.append("Location", "next");
    const rel = (try locationUrl(allocator, response, "http://a.test/dir/page#frag")).?;
    defer allocator.free(rel);
    try std.testing.expectEqualStrings("http://a.test/dir/next#frag", rel);

    // Two Location headers: failure.
    try response.header_list.append("Location", "/other");
    try std.testing.expectError(error.InvalidLocation, locationUrl(allocator, response, "http://a.test/"));

    // Not a redirect status: null, whatever the headers say.
    response.status = 200;
    try std.testing.expect((try locationUrl(allocator, response, "http://a.test/")) == null);
}

test "locationUrl - of a response with no URL of its own, which a script made" {
    const allocator = std.testing.allocator;
    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    response.status = 302;
    try response.header_list.append("Location", "next");
    const asked = (try locationUrl(allocator, response, "http://a.test/dir/page?q#frag")).?;
    defer allocator.free(asked);
    try std.testing.expectEqualStrings("http://a.test/dir/next#frag", asked);
    // One from the network is below its own URL, wherever the request is by now.
    try response.addUrl("http://b.test/other/page");
    const own = (try locationUrl(allocator, response, "http://a.test/dir/page")).?;
    defer allocator.free(own);
    try std.testing.expectEqualStrings("http://b.test/other/next", own);
}

test "HTTP fetch step 4.4: a CORS-tainted response - a 304 too - must pass the CORS check" {
    const allocator = std.testing.allocator;
    const FetchController = @import("../internal/fetch_controller.zig").FetchController;
    const FetchTimingInfo = @import("../internal/fetch_timing.zig").FetchTimingInfo;

    const request = try InternalRequest.init(allocator, "http://b.test/x");
    defer request.deinit();
    try request.setOrigin("http://a.test");
    request.response_tainting = .cors;
    const controller = try FetchController.init(allocator);
    defer controller.deinit();
    var timing = FetchTimingInfo.init(allocator);
    defer timing.deinit();
    const params = try FetchParams.init(allocator, request, controller, &timing);
    defer params.deinit();

    // A 304 without `Access-Control-Allow-Origin`: a network error.
    const not_modified = try InternalResponse.init(allocator);
    not_modified.status = 304;
    try std.testing.expectError(HttpFetchError.CorsError, httpFetchFinish(allocator, params, .{}, not_modified));

    // With it: the response.
    const allowed = try InternalResponse.init(allocator);
    allowed.status = 304;
    try allowed.header_list.append("Access-Control-Allow-Origin", "http://a.test");
    const next = try httpFetchFinish(allocator, params, .{}, allowed);
    try std.testing.expect(next.response == allowed);
    allowed.deinit();

    // A "basic" response is not checked.
    request.response_tainting = .basic;
    const basic = try InternalResponse.init(allocator);
    const basic_next = try httpFetchFinish(allocator, params, .{}, basic);
    try std.testing.expect(basic_next.response == basic);
    basic.deinit();
}

test "append a request Origin header: cors and websocket always, other GET/HEAD never, the rest by referrer policy" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "http://b.test/x");
    defer request.deinit();

    // Still "client": none.
    try std.testing.expect((try requestOriginHeader(allocator, request, request.referrer_policy)) == null);

    try request.setOrigin("https://a.test");
    request.response_tainting = .cors;
    request.mode = .cors;
    {
        const value = (try requestOriginHeader(allocator, request, request.referrer_policy)).?;
        defer allocator.free(value);
        try std.testing.expectEqualStrings("https://a.test", value);
    }

    // A same-origin GET: none.
    request.response_tainting = .basic;
    try std.testing.expect((try requestOriginHeader(allocator, request, request.referrer_policy)) == null);

    // A POST in cors mode: the origin, whatever the referrer policy.
    try request.setMethod("POST");
    request.referrer_policy = .no_referrer;
    {
        const value = (try requestOriginHeader(allocator, request, request.referrer_policy)).?;
        defer allocator.free(value);
        try std.testing.expectEqualStrings("https://a.test", value);
    }

    // A no-cors POST: "no-referrer" hides it, and so does a downgrade from
    // https under "strict-origin-when-cross-origin"; "unsafe-url" does not.
    request.mode = .no_cors;
    {
        const value = (try requestOriginHeader(allocator, request, request.referrer_policy)).?;
        defer allocator.free(value);
        try std.testing.expectEqualStrings("null", value);
    }
    request.referrer_policy = .strict_origin_when_cross_origin;
    {
        const value = (try requestOriginHeader(allocator, request, request.referrer_policy)).?;
        defer allocator.free(value);
        try std.testing.expectEqualStrings("null", value);
    }
    request.referrer_policy = .unsafe_url;
    {
        const value = (try requestOriginHeader(allocator, request, request.referrer_policy)).?;
        defer allocator.free(value);
        try std.testing.expectEqualStrings("https://a.test", value);
    }
}

test "HTTP-network-or-cache fetch sends the Origin header without adding it to the request" {
    const allocator = std.testing.allocator;
    const FetchController = @import("../internal/fetch_controller.zig").FetchController;
    const FetchTimingInfo = @import("../internal/fetch_timing.zig").FetchTimingInfo;

    const request = try InternalRequest.init(allocator, "http://b.test/x");
    defer request.deinit();
    try request.setOrigin("http://a.test");
    request.mode = .cors;
    request.response_tainting = .cors;
    const controller = try FetchController.init(allocator);
    defer controller.deinit();
    var timing = FetchTimingInfo.init(allocator);
    defer timing.deinit();
    const params = try FetchParams.init(allocator, request, controller, &timing);
    defer params.deinit();

    const started = try httpNetworkOrCacheFetchStart(allocator, params, .{});
    const network_request = started.network.request;
    defer freeNetworkRequest(allocator, network_request);
    var origin: ?[]const u8 = null;
    for (network_request.headers) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "Origin")) origin = header.value;
    }
    try std.testing.expectEqualStrings("http://a.test", origin.?);
    try std.testing.expect(!request.header_list.contains("Origin"));
}

// GitHub #2190; what the two limits are of: tests/fetch/sites2_connect_limit_test.zig.
test "a fetch's network request has 30 seconds to be connected, and 30 for its TLS handshake" {
    const allocator = std.testing.allocator;
    const FetchController = @import("../internal/fetch_controller.zig").FetchController;
    const FetchTimingInfo = @import("../internal/fetch_timing.zig").FetchTimingInfo;

    const request = try InternalRequest.init(allocator, "https://pixel.test/p.gif");
    defer request.deinit();
    const controller = try FetchController.init(allocator);
    defer controller.deinit();
    var timing = FetchTimingInfo.init(allocator);
    defer timing.deinit();
    const params = try FetchParams.init(allocator, request, controller, &timing);
    defer params.deinit();

    const started = try httpNetworkOrCacheFetchStart(allocator, params, .{});
    const network_request = started.network.request;
    defer freeNetworkRequest(allocator, network_request);
    try std.testing.expectEqual(@as(u32, 30_000), network_request.connect_timeout_ms);
    try std.testing.expectEqual(@as(u32, 30_000), network_request.tls_handshake_timeout_ms);
}

test "includeCredentials: include always, same-origin only while tainting is basic, omit never" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "http://b.test/x");
    defer request.deinit();
    request.credentials_mode = .same_origin;
    try std.testing.expect(httpNetworkFetchUsesCookies(request));
    request.response_tainting = .cors;
    try std.testing.expect(!httpNetworkFetchUsesCookies(request));
    request.credentials_mode = .include;
    try std.testing.expect(httpNetworkFetchUsesCookies(request));
    request.credentials_mode = .omit;
    request.response_tainting = .basic;
    try std.testing.expect(!httpNetworkFetchUsesCookies(request));
}

test "CORS-preflight fetch: an OPTIONS request with the method, the unsafe header names and the origin" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "http://b.test/x");
    defer request.deinit();
    try request.setOrigin("http://a.test");
    try request.setReferrerUrl("http://a.test/page");
    try request.setMethod("PUT");
    try request.header_list.append("X-B", "1");
    try request.header_list.append("Content-Type", "text/plain");
    try request.header_list.append("x-a", "2");

    try std.testing.expect(try corsPreflightNeeded(allocator, request));
    const preflight = try corsPreflightFetchStart(allocator, request);
    defer freeNetworkRequest(allocator, preflight);
    try std.testing.expectEqualStrings("OPTIONS", preflight.method);
    try std.testing.expectEqualStrings("http://b.test/x", preflight.url);
    // In Chrome 157's order for a preflight (network/wire_order.zig), with
    // 8.20's Connection and Accept-Encoding (no br/zstd to an http: URL) and
    // the platform's Accept-Language, if it has one ([ruling net2-8] c).
    const expected = [_][2][]const u8{
        .{ "Connection", "keep-alive" },
        .{ "Accept", "*/*" },
        .{ "Access-Control-Request-Method", "PUT" },
        // Sorted, lowercased, joined by a bare comma.
        .{ "Access-Control-Request-Headers", "x-a,x-b" },
        .{ "Origin", "http://a.test" },
        .{ "User-Agent", default_user_agent },
        .{ "Referer", "http://a.test/page" },
        .{ "Accept-Encoding", "gzip, deflate" },
    };
    try std.testing.expect(preflight.headers.len == expected.len or preflight.headers.len == expected.len + 1);
    for (expected, preflight.headers[0..expected.len]) |want, got| {
        try std.testing.expectEqualStrings(want[0], got.name);
        try std.testing.expectEqualStrings(want[1], got.value);
    }
    if (preflight.headers.len > expected.len) try std.testing.expectEqualStrings("Accept-Language", preflight.headers[expected.len].name);
}

test "Sec-GPC is what the request's page began with, or else what the Browser is asked for now, on a preflight too" {
    const allocator = std.testing.allocator;
    var context = network.NetworkContext.init(allocator);
    defer context.deinit();
    const request = try InternalRequest.init(allocator, "http://b.test/x");
    defer request.deinit();
    try request.setOrigin("http://a.test");
    try request.setMethod("PUT");
    // Whose Browser is not known, a request of a page's, and one that no page makes.
    for ([_]struct { ?bool, ?bool, bool }{ .{ null, null, false }, .{ true, false, true }, .{ false, true, false }, .{ null, true, true }, .{ null, false, false } }) |row| {
        request.global_privacy_control = row[0];
        request.network = if (row[1]) |asked| asked: {
            context.setPrivacyControl(asked);
            break :asked &context;
        } else null;
        try std.testing.expectEqual(row[2], saysPrivacyControl(request));
        const preflight = try corsPreflightFetchStart(allocator, request);
        defer freeNetworkRequest(allocator, preflight);
        var count: usize = 0;
        for (preflight.headers) |header| if (std.mem.eql(u8, header.name, privacy_control_name)) {
            count += 1;
            try std.testing.expectEqualStrings("1", header.value);
        };
        try std.testing.expectEqual(@intFromBool(row[2]), count);
        const copy = try request.clone();
        defer copy.deinit();
        try std.testing.expectEqual(row[0], copy.global_privacy_control);
    }
}

fn preflightAnswer(status: u16, headers: []NetworkResponse.Header) NetworkResponse {
    return .{
        .allocator = std.testing.allocator,
        .status = status,
        .http_version = .http_1_1,
        .headers = headers,
        .body = null,
        .final_url = null,
        .total_time_ms = 0,
        .time_to_first_byte_ms = 0,
        .redirect_count = 0,
        .remote_ip = null,
        .remote_port = null,
    };
}

test "CORS-preflight fetch step 7: the answer must allow the origin, the method and every unsafe header" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "http://b.test/x");
    defer request.deinit();
    try request.setOrigin("http://a.test");
    try request.setMethod("PUT");
    try request.header_list.append("X-A", "1");

    var allowed = [_]NetworkResponse.Header{
        .{ .name = "Access-Control-Allow-Origin", .value = "http://a.test" },
        .{ .name = "Access-Control-Allow-Methods", .value = "GET, PUT" },
        .{ .name = "Access-Control-Allow-Headers", .value = "x-a" },
    };
    try std.testing.expect(try corsPreflightFetchFinish(allocator, request, &preflightAnswer(200, &allowed)));
    // Not an ok status.
    try std.testing.expect(!try corsPreflightFetchFinish(allocator, request, &preflightAnswer(302, &allowed)));

    // No such method; methods compare byte for byte.
    var wrong_case = [_]NetworkResponse.Header{
        .{ .name = "Access-Control-Allow-Origin", .value = "http://a.test" },
        .{ .name = "Access-Control-Allow-Methods", .value = "put" },
        .{ .name = "Access-Control-Allow-Headers", .value = "X-A" },
    };
    try std.testing.expect(!try corsPreflightFetchFinish(allocator, request, &preflightAnswer(200, &wrong_case)));

    // A header left out; then `*`, which serves without credentials only.
    var wildcard = [_]NetworkResponse.Header{
        .{ .name = "Access-Control-Allow-Origin", .value = "http://a.test" },
        .{ .name = "Access-Control-Allow-Methods", .value = "*" },
        .{ .name = "Access-Control-Allow-Headers", .value = "*" },
        .{ .name = "Access-Control-Allow-Credentials", .value = "true" },
    };
    try std.testing.expect(try corsPreflightFetchFinish(allocator, request, &preflightAnswer(200, &wildcard)));
    request.credentials_mode = .include;
    try std.testing.expect(!try corsPreflightFetchFinish(allocator, request, &preflightAnswer(200, &wildcard)));
    request.credentials_mode = .same_origin;

    // `Authorization` is never covered by `*`.
    try request.header_list.append("Authorization", "x");
    try std.testing.expect(!try corsPreflightFetchFinish(allocator, request, &preflightAnswer(200, &wildcard)));

    // A value that is not a token list is failure.
    var broken = [_]NetworkResponse.Header{
        .{ .name = "Access-Control-Allow-Origin", .value = "http://a.test" },
        .{ .name = "Access-Control-Allow-Methods", .value = "PUT, not a token" },
    };
    try std.testing.expect(!try corsPreflightFetchFinish(allocator, request, &preflightAnswer(200, &broken)));
}

test "CORS-preflight fetch step 7.4: with the use-CORS-preflight flag, no Allow-Methods allows request's method" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "http://b.test/x");
    defer request.deinit();
    try request.setOrigin("http://a.test");
    try request.setMethod("PUT");
    var bare = [_]NetworkResponse.Header{
        .{ .name = "Access-Control-Allow-Origin", .value = "*" },
    };
    try std.testing.expect(!try corsPreflightFetchFinish(allocator, request, &preflightAnswer(200, &bare)));
    request.use_cors_preflight = true;
    try std.testing.expect(try corsPreflightFetchFinish(allocator, request, &preflightAnswer(200, &bare)));
}

test "HTTP-network-or-cache fetch step 14: a 401 to a stream upload from a window is a network error" {
    const allocator = std.testing.allocator;
    const Body = @import("../internal/body.zig").Body;

    var window_token: u8 = 0;
    const request = try InternalRequest.init(allocator, "https://a.test/upload");
    defer request.deinit();
    try request.setOrigin("https://a.test");
    try request.setMethod("POST");
    request.traversable_for_user_prompts = .{ .traversable = .{ .tab = 1, .window = &window_token } };
    request.body = .{ .body = try Body.fromSource(allocator, .none, 0) };

    const controller = try @import("../internal/fetch_controller.zig").FetchController.init(allocator);
    defer controller.deinit();
    var timing = @import("../internal/fetch_timing.zig").FetchTimingInfo.init(allocator);
    defer timing.deinit();
    const params = try FetchParams.init(allocator, request, controller, &timing);
    defer params.deinit();

    // A 401: the body cannot be sent again for the credentials a prompt
    // would ask for, so a network error.
    const unauthorized = try InternalResponse.init(allocator);
    unauthorized.status = 401;
    const refused = (try httpNetworkOrCacheFetchFinish(allocator, params, .{}, unauthorized)).response;
    defer refused.deinit();
    try std.testing.expect(isNetworkError(refused));

    // Any other status goes on as it is.
    const ok = try InternalResponse.init(allocator);
    ok.status = 200;
    const kept = (try httpNetworkOrCacheFetchFinish(allocator, params, .{}, ok)).response;
    try std.testing.expect(kept == ok);
    kept.deinit();

    // With no traversable to prompt in (a worker's request), the 401 stands.
    request.traversable_for_user_prompts = .no_traversable;
    const worker_401 = try InternalResponse.init(allocator);
    worker_401.status = 401;
    const stands = (try httpNetworkOrCacheFetchFinish(allocator, params, .{}, worker_401)).response;
    try std.testing.expect(stands == worker_401);
    stands.deinit();

    // Nor for a CORS request, or one without credentials.
    request.traversable_for_user_prompts = .{ .traversable = .{ .tab = 1, .window = &window_token } };
    request.response_tainting = .cors;
    const cors_401 = try InternalResponse.init(allocator);
    cors_401.status = 401;
    const cors_kept = (try httpNetworkOrCacheFetchFinish(allocator, params, .{}, cors_401)).response;
    try std.testing.expect(cors_kept == cors_401);
    cors_kept.deinit();
}

test "HTTP-redirect fetch step 19: a redirect's Referrer-Policy becomes the request's" {
    const allocator = std.testing.allocator;
    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    try std.testing.expect((try referrerPolicyOf(allocator, response)) == null);
    try response.header_list.append("Referrer-Policy", "no-referrer, bogus");
    try response.header_list.append("Referrer-Policy", "origin");
    try std.testing.expectEqual(internal_request.ReferrerPolicy.origin, (try referrerPolicyOf(allocator, response)).?);
}

test "HTTP-network-or-cache fetch step 8.11: a URL referrer is sent as Referer, after Origin on the wire" {
    const allocator = std.testing.allocator;
    const FetchController = @import("../internal/fetch_controller.zig").FetchController;
    const FetchTimingInfo = @import("../internal/fetch_timing.zig").FetchTimingInfo;

    const request = try InternalRequest.init(allocator, "http://b.test/x");
    defer request.deinit();
    try request.setOrigin("http://a.test");
    try request.setReferrerUrl("http://a.test/page");
    request.mode = .cors;
    request.response_tainting = .cors;
    const controller = try FetchController.init(allocator);
    defer controller.deinit();
    var timing = FetchTimingInfo.init(allocator);
    defer timing.deinit();
    const params = try FetchParams.init(allocator, request, controller, &timing);
    defer params.deinit();

    const started = try httpNetworkOrCacheFetchStart(allocator, params, .{});
    const network_request = started.network.request;
    defer freeNetworkRequest(allocator, network_request);
    var referer_at: ?usize = null;
    var origin_at: ?usize = null;
    for (network_request.headers, 0..) |header, i| {
        if (std.mem.eql(u8, header.name, "Referer")) {
            referer_at = i;
            try std.testing.expectEqualStrings("http://a.test/page", header.value);
        }
        if (std.mem.eql(u8, header.name, "Origin")) origin_at = i;
    }
    // Step 8.11 appends Referer before 8.12's Origin; on the wire they go in
    // Chrome 157's order, Origin (the network service's CORS step) before
    // Referer (URLRequestHttpJob) - network/wire_order.zig, queue 247.
    try std.testing.expect(origin_at.? < referer_at.?);
    try std.testing.expect(!request.header_list.contains("Referer"));
}

test "HTTP-network-or-cache fetch step 8.14 adds Sec-Purpose after the CORS header decision" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "https://other.test/resource");
    defer request.deinit();
    try request.setOrigin("https://example.test");
    request.mode = .cors;
    request.initiator = .prefetch;
    var added: std.ArrayListUnmanaged(NetworkRequest.Header) = .empty;
    defer {
        for (added.items) |header| allocator.free(header.value);
        added.deinit(allocator);
    }
    try httpRequestHeaders(allocator, request, &added);
    var count: usize = 0;
    for (added.items) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "Sec-Purpose")) {
            count += 1;
            try std.testing.expectEqualStrings("prefetch", header.value);
        }
        try std.testing.expect(!std.ascii.eqlIgnoreCase(header.name, "Purpose"));
        try std.testing.expect(!std.ascii.eqlIgnoreCase(header.name, "X-moz"));
    }
    try std.testing.expectEqual(@as(usize, 1), count);
    try std.testing.expect(!request.header_list.contains("Sec-Purpose"));
    for (added.items) |header| allocator.free(header.value);
    added.clearRetainingCapacity();
    request.initiator = .empty;
    try httpRequestHeaders(allocator, request, &added);
    for (added.items) |header| try std.testing.expect(!std.ascii.eqlIgnoreCase(header.name, "Sec-Purpose"));
}

test "HTTP-network-or-cache fetch step 8.21: includeCredentials sends the jar's cookies, last" {
    const allocator = std.testing.allocator;
    var jar = @import("cookiestore").CookieJar.init(allocator);
    defer jar.deinit();
    try @import("cookiestore").http_integration.processSetCookieHeaders(allocator, &jar, &.{"sid=1; Path=/"}, "/", .{ .is_secure = false, .host = "a.test", .http_only_allowed = true });

    const request = try InternalRequest.init(allocator, "http://a.test/x");
    defer request.deinit();
    request.cookie_jar = &jar;
    request.credentials_mode = .include;

    var added: std.ArrayListUnmanaged(NetworkRequest.Header) = .empty;
    defer {
        for (added.items) |h| allocator.free(h.value);
        added.deinit(allocator);
    }
    try httpRequestHeaders(allocator, request, &added);
    const last = added.items[added.items.len - 1];
    try std.testing.expectEqualStrings("Cookie", last.name);
    try std.testing.expectEqualStrings("sid=1", last.value);

    // includeCredentials false: no Cookie.
    for (added.items) |h| allocator.free(h.value);
    added.clearRetainingCapacity();
    request.credentials_mode = .omit;
    try httpRequestHeaders(allocator, request, &added);
    for (added.items) |h| try std.testing.expect(!std.ascii.eqlIgnoreCase(h.name, "Cookie"));
}

test "a DevTools client's header takes the place of the one that step 8 makes, and asks no server for leave" {
    const allocator = std.testing.allocator;
    var jar = @import("cookiestore").CookieJar.init(allocator);
    defer jar.deinit();
    // One that goes to another site's request.
    try @import("cookiestore").http_integration.processSetCookieHeaders(allocator, &jar, &.{"sid=1; Path=/; SameSite=None; Secure"}, "/", .{ .is_secure = true, .host = "b.test", .http_only_allowed = true });
    const request = try InternalRequest.init(allocator, "https://b.test/x");
    defer request.deinit();
    request.cookie_jar = &jar;
    request.credentials_mode = .include;
    request.mode = .cors;
    try request.setOrigin("https://a.test");
    try request.setMethod("POST");
    const own = [_][2][]const u8{ .{ "cookie", "mine=2" }, .{ "Origin", "https://c.test" }, .{ "sec-ch-ua", "x" }, .{ "sec-ch-ua-mobile", "x" }, .{ "sec-ch-ua-platform", "x" } };

    var added: std.ArrayListUnmanaged(NetworkRequest.Header) = .empty;
    defer {
        for (added.items) |header| allocator.free(header.value);
        added.deinit(allocator);
    }
    for ([_]usize{ own.len, 0 }) |count| {
        for (added.items) |header| allocator.free(header.value);
        added.clearRetainingCapacity();
        try httpRequestHeaders(allocator, request, &added);
        var made: usize = 0;
        for (added.items) |header| {
            for (own) |mine| made += @intFromBool(std.ascii.eqlIgnoreCase(header.name, mine[0]));
        }
        try std.testing.expectEqual(count, made);
        if (count == 0) break;
        try std.testing.expect(!try corsPreflightNeeded(allocator, request));
        for (own) |mine| try request.header_list.append(mine[0], mine[1]);
        request.has_client_headers = true;
    }

    try std.testing.expect(!try corsPreflightNeeded(allocator, request));
    try request.header_list.append("X-Test", "1");
    try std.testing.expect(try corsPreflightNeeded(allocator, request));
    const preflight = try corsPreflightFetchStart(allocator, request);
    defer freeNetworkRequest(allocator, preflight);
    const asked = for (preflight.headers) |header| {
        if (std.mem.eql(u8, header.name, "Access-Control-Request-Headers")) break header.value;
    } else "";
    try std.testing.expectEqualStrings("x-test", asked);

    // A service worker's copy of it is one as well.
    const copy = try request.clone();
    defer copy.deinit();
    try std.testing.expect(copy.has_client_headers);
}

test "HTTP-network fetch step 16: includeCredentials stores the response's Set-Cookie" {
    const allocator = std.testing.allocator;
    var jar = @import("cookiestore").CookieJar.init(allocator);
    defer jar.deinit();
    const request = try InternalRequest.init(allocator, "http://a.test/x");
    defer request.deinit();
    request.cookie_jar = &jar;
    const controller = try @import("../internal/fetch_controller.zig").FetchController.init(allocator);
    defer controller.deinit();
    var timing = @import("../internal/fetch_timing.zig").FetchTimingInfo.init(allocator);
    defer timing.deinit();
    const params = try FetchParams.init(allocator, request, controller, &timing);
    defer params.deinit();

    var headers = [_]NetworkResponse.Header{.{ .name = "Set-Cookie", .value = "sid=1; Path=/" }};
    const answer = preflightAnswer(200, &headers);
    request.credentials_mode = .omit;
    const ignored = try httpNetworkFetchFinish(allocator, params, &answer, 0, null);
    ignored.deinit();
    try std.testing.expectEqual(0, jar.count());

    request.credentials_mode = .same_origin;
    const stored = try httpNetworkFetchFinish(allocator, params, &answer, 0, null);
    stored.deinit();
    try std.testing.expectEqual(1, jar.count());
}

test "HTTP-network-or-cache fetch step 8: User-Agent, a null body's Content-Length, and the cache headers" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "http://a.test/x");
    defer request.deinit();
    try request.setMethod("POST");
    request.cache_mode = .no_store;
    try request.header_list.append("Range", "bytes=0-1");

    var added: std.ArrayListUnmanaged(NetworkRequest.Header) = .empty;
    defer {
        for (added.items) |h| allocator.free(h.value);
        added.deinit(allocator);
    }
    try httpRequestHeaders(allocator, request, &added);
    const want = [_][2][]const u8{
        .{ "Content-Length", "0" },
        .{ "User-Agent", default_user_agent },
        .{ "Connection", "keep-alive" },
        .{ "Pragma", "no-cache" },
        .{ "Cache-Control", "no-cache" },
        .{ "Accept-Encoding", "identity" },
    };
    try std.testing.expectEqual(want.len, added.items.len);
    for (want, added.items) |w, got| {
        try std.testing.expectEqualStrings(w[0], got.name);
        try std.testing.expectEqualStrings(w[1], got.value);
    }

    // A request's own User-Agent and Cache-Control stand; a conditional
    // request in "default" mode is "no-store".
    for (added.items) |h| allocator.free(h.value);
    added.clearRetainingCapacity();
    try request.setMethod("GET");
    request.cache_mode = .default;
    request.header_list.delete("Range");
    try request.header_list.append("User-Agent", "mine");
    try request.header_list.append("If-None-Match", "x");
    try httpRequestHeaders(allocator, request, &added);
    try std.testing.expectEqual(4, added.items.len);
    try std.testing.expectEqualStrings("Connection", added.items[0].name);
    try std.testing.expectEqualStrings("keep-alive", added.items[0].value);
    try std.testing.expectEqualStrings("Pragma", added.items[1].name);
    try std.testing.expectEqualStrings("Cache-Control", added.items[2].name);
    // 8.20: the content codings HTTP-network fetch undoes (no Range now).
    try std.testing.expectEqualStrings("Accept-Encoding", added.items[3].name);
    try std.testing.expectEqualStrings("gzip, deflate", added.items[3].value);
}

test "HTTP-network-or-cache fetch steps 8.5-8.9: Content-Length is the body's length, and a body of null length (a stream) has none" {
    const allocator = std.testing.allocator;
    const Body = @import("../internal/body.zig").Body;
    const request = try InternalRequest.init(allocator, "http://a.test/x");
    defer request.deinit();
    try request.setMethod("POST");

    var added: std.ArrayListUnmanaged(NetworkRequest.Header) = .empty;
    defer added.deinit(allocator);
    const contentLength = struct {
        fn of(a: Allocator, r: *InternalRequest, list: *std.ArrayListUnmanaged(NetworkRequest.Header)) !?[]const u8 {
            for (list.items) |h| a.free(h.value);
            list.clearRetainingCapacity();
            try httpRequestHeaders(a, r, list);
            var found: ?[]const u8 = null;
            for (list.items) |h| if (std.ascii.eqlIgnoreCase(h.name, "Content-Length")) {
                if (found != null) return error.TwoContentLengths;
                found = h.value;
            };
            return found;
        }
    }.of;
    defer for (added.items) |h| allocator.free(h.value);

    // 8.8: a byte sequence's length.
    request.body = .{ .bytes = "abc" };
    try std.testing.expectEqualStrings("3", (try contentLength(allocator, request, &added)).?);
    // 8.8: a body's length.
    request.body = .{ .body = try Body.fromBytes(allocator, "hello") };
    try std.testing.expectEqualStrings("5", (try contentLength(allocator, request, &added)).?);
    request.body.?.body.deinit();
    // 8.5: a body made from a ReadableStream has a null length, so no
    // Content-Length - whatever bytes it holds so far.
    const stream_body = try Body.fromSource(allocator, .none, null);
    try stream_body.data.appendSlice(allocator, "partial");
    request.body = .{ .body = stream_body };
    try std.testing.expectEqual(@as(?[]const u8, null), try contentLength(allocator, request, &added));
    stream_body.deinit();
    // 8.7: a null body's POST and PUT send `0`; GET sends none.
    request.body = null;
    try std.testing.expectEqualStrings("0", (try contentLength(allocator, request, &added)).?);
    try request.setMethod("PUT");
    try std.testing.expectEqualStrings("0", (try contentLength(allocator, request, &added)).?);
    try request.setMethod("GET");
    try std.testing.expectEqual(@as(?[]const u8, null), try contentLength(allocator, request, &added));
}

test "HTTP fetch step 4.5: the TAO check - basic tainting, `*`, the request's origin - else the timing allow failed flag" {
    const allocator = std.testing.allocator;
    const Case = struct { tainting: internal_request.ResponseTainting, tao: ?[]const u8, failed: bool };
    for ([_]Case{
        .{ .tainting = .basic, .tao = null, .failed = false },
        .{ .tainting = .cors, .tao = null, .failed = true },
        .{ .tainting = .cors, .tao = "*", .failed = false },
        .{ .tainting = .cors, .tao = "http://other.test, http://a.test", .failed = false },
        .{ .tainting = .@"opaque", .tao = "http://other.test", .failed = true },
    }) |case| {
        const request = try InternalRequest.init(allocator, "http://b.test/x");
        defer request.deinit();
        try request.setOrigin("http://a.test");
        request.response_tainting = case.tainting;
        const controller = try @import("../internal/fetch_controller.zig").FetchController.init(allocator);
        defer controller.deinit();
        var timing = @import("../internal/fetch_timing.zig").FetchTimingInfo.init(allocator);
        defer timing.deinit();
        const params = try FetchParams.init(allocator, request, controller, &timing);
        defer params.deinit();
        const response = try InternalResponse.init(allocator);
        response.status = 200;
        try response.header_list.append("Access-Control-Allow-Origin", "*");
        if (case.tao) |values| try response.header_list.append("Timing-Allow-Origin", values);
        const next = try httpFetchFinish(allocator, params, .{}, response);
        next.response.deinit();
        try std.testing.expectEqual(case.failed, request.timing_allow_failed);
    }
}

test "the TAO check fails once the request's timing allow failed flag is set (an earlier response in the redirect chain)" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "http://a.test/x");
    defer request.deinit();
    try request.setOrigin("http://a.test");
    request.timing_allow_failed = true;
    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    try response.header_list.append("Timing-Allow-Origin", "*");
    try std.testing.expect(!taoCheckPasses(request, response));
}

test "HTTP-network fetch: the connection timing info and the request and response start times come from the network's own" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "http://a.test/x");
    defer request.deinit();
    const controller = try @import("../internal/fetch_controller.zig").FetchController.init(allocator);
    defer controller.deinit();
    var timing = @import("../internal/fetch_timing.zig").FetchTimingInfo.init(allocator);
    defer timing.deinit();
    const params = try FetchParams.init(allocator, request, controller, &timing);
    defer params.deinit();

    var answer = preflightAnswer(200, &.{});
    answer.dns_lookup_time_ms = 2;
    answer.connect_time_ms = 5;
    answer.pretransfer_time_ms = 6;
    answer.time_to_first_byte_ms = 10;
    const fresh = try httpNetworkFetchFinish(allocator, params, &answer, 100, null);
    fresh.deinit();
    const connection = timing.final_connection_timing_info.?;
    try std.testing.expectEqual(@as(f64, 100), connection.domain_lookup_start_time);
    try std.testing.expectEqual(@as(f64, 102), connection.domain_lookup_end_time);
    try std.testing.expectEqual(@as(f64, 102), connection.connection_start_time);
    try std.testing.expectEqual(@as(f64, 105), connection.connection_end_time);
    try std.testing.expectEqual(@as(f64, 0), connection.secure_connection_start_time);
    try std.testing.expectEqualStrings("http/1.1", connection.alpn_negotiated_protocol);
    try std.testing.expectEqual(@as(f64, 106), timing.final_network_request_start_time);
    try std.testing.expectEqual(@as(f64, 110), timing.final_network_response_start_time);

    // A reused connection took no time to obtain: every connection time is
    // the fetch's post-redirect start.
    answer.connection_reused = true;
    timing.post_redirect_start_time = 200;
    const reused = try httpNetworkFetchFinish(allocator, params, &answer, 200, null);
    reused.deinit();
    const again = timing.final_connection_timing_info.?;
    try std.testing.expectEqual(@as(f64, 200), again.domain_lookup_end_time);
    try std.testing.expectEqual(@as(f64, 200), again.connection_end_time);
}

/// A file-backed body's lazy source, for the tests below: it counts its
/// references and answers its bytes.
const TestLazyFile = struct {
    refs: u32 = 1,
    const Body = @import("../internal/body.zig").Body;
    const ops: Body.LazySource.Ops = .{ .retain = &retain, .release = &release, .read = &read };

    fn retain(ctx: *anyopaque) void {
        const self: *TestLazyFile = @ptrCast(@alignCast(ctx));
        self.refs += 1;
    }
    fn release(ctx: *anyopaque) void {
        const self: *TestLazyFile = @ptrCast(@alignCast(ctx));
        self.refs -= 1;
    }
    fn read(_: *anyopaque, allocator: Allocator) Body.LazySource.ReadError![]u8 {
        return allocator.dupe(u8, "file-bytes");
    }
    fn source(self: *TestLazyFile) Body.LazySource {
        return .{ .ctx = self, .ops = &ops };
    }
};

test "HTTP-network-or-cache fetch step 15.2.2: re-extracting a file-backed body keeps its lazy source, not its empty bytes" {
    const allocator = std.testing.allocator;
    const Body = @import("../internal/body.zig").Body;
    var file: TestLazyFile = .{};
    const request = try InternalRequest.init(allocator, "https://a.test/upload");
    defer request.deinit();
    request.body = .{ .body = try Body.fromLazy(allocator, .{ .blob = &file }, file.source(), 10) };

    try reextractBody(request);
    const body = request.body.?.body;
    try std.testing.expect(body.lazy != null);
    try std.testing.expectEqual(@as(?u64, 10), body.length);
    try std.testing.expect(body.source == .blob);
    // The old body's reference went with it; the new one holds its own.
    try std.testing.expectEqual(@as(u32, 1), file.refs);
    const bytes = try body.lazy.?.read(allocator);
    defer allocator.free(bytes);
    try std.testing.expectEqualStrings("file-bytes", bytes);
}

test "HTTP-network fetch: a body whose file was never read is a network error, never an empty upload" {
    const allocator = std.testing.allocator;
    const Body = @import("../internal/body.zig").Body;
    var file: TestLazyFile = .{};
    const request = try InternalRequest.init(allocator, "https://a.test/upload");
    defer request.deinit();
    try request.setOrigin("https://a.test");
    try request.setMethod("POST");
    request.body = .{ .body = try Body.fromLazy(allocator, .{ .blob = &file }, file.source(), 10) };

    const controller = try @import("../internal/fetch_controller.zig").FetchController.init(allocator);
    defer controller.deinit();
    var timing = @import("../internal/fetch_timing.zig").FetchTimingInfo.init(allocator);
    defer timing.deinit();
    const params = try FetchParams.init(allocator, request, controller, &timing);
    defer params.deinit();
    switch (try httpNetworkOrCacheFetchStart(allocator, params, .{})) {
        .response => |response| {
            defer response.deinit();
            try std.testing.expect(isNetworkError(response));
        },
        else => return error.TestExpectedNetworkError,
    }
}

test "wire order: who builds a request, in Chrome's terms (queue 247)" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "https://a.test/x");
    defer request.deinit();
    try std.testing.expectEqual(network.wire_order.Initiator.document, wireInitiator(request));
    request.mode = .navigate;
    try std.testing.expectEqual(network.wire_order.Initiator.navigation, wireInitiator(request));
    request.mode = .same_origin;
    for ([_]internal_request.Destination{ .worker, .sharedworker, .serviceworker }) |destination| {
        request.destination = destination;
        try std.testing.expectEqual(network.wire_order.Initiator.worker_script, wireInitiator(request));
    }
    request.destination = .empty;
    // A worker global's request carries its user agent client (BORROWED;
    // only its identity is read here).
    var global_token: u8 = 0;
    request.user_agent_client = &global_token;
    try std.testing.expectEqual(network.wire_order.Initiator.worker, wireInitiator(request));
}

test "client hints: a document's secure request gets the three low-entropy hints, a worker's none ([ruling net2-7] Q1)" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "https://a.test/x");
    defer request.deinit();
    try request.setOrigin("https://a.test");
    var added: std.ArrayListUnmanaged(NetworkRequest.Header) = .empty;
    defer {
        for (added.items) |header| allocator.free(header.value);
        added.deinit(allocator);
    }
    try httpRequestHeaders(allocator, request, &added);
    var hints: usize = 0;
    for (added.items) |header| {
        if (std.mem.eql(u8, header.name, "sec-ch-ua")) {
            hints += 1;
            try std.testing.expectEqualStrings(user_agent.sec_ch_ua, header.value);
        }
        if (std.mem.eql(u8, header.name, "sec-ch-ua-mobile")) hints += 1;
        if (std.mem.eql(u8, header.name, "sec-ch-ua-platform")) hints += 1;
    }
    try std.testing.expectEqual(@as(usize, 3), hints);

    for (added.items) |header| allocator.free(header.value);
    added.clearRetainingCapacity();
    var global_token: u8 = 0;
    request.user_agent_client = &global_token;
    try httpRequestHeaders(allocator, request, &added);
    for (added.items) |header| try std.testing.expect(!std.mem.startsWith(u8, header.name, "sec-ch-ua"));
}

//! The remote end's fetch observer: Network events, kept bodies, and the
//! hooks of Fetch interception, for a Browser's page sessions
//! (tmp/plans/cdp-part1-design.md 3.9-3.10).
//!
//! Installed on the Browser's network context (fetch.network.observer, the
//! generic slot) while the remote end is on the Browser (BrowserSide), it
//! turns Fetch's steps into Network.requestWillBeSent, responseReceived,
//! dataReceived, loadingFinished, loadingFailed and requestServedFromCache
//! for every page session of the request's tab with Network enabled -
//! Blink's InspectorNetworkAgent at its probe points (third_party/blink/
//! renderer/core/inspector/inspector_network_agent.cc WillSendRequest,
//! DidReceiveResourceResponse, DidReceiveData, DidFinishLoading,
//! DidFailLoading) - and Network.requestWillBeSentExtraInfo /
//! responseReceivedExtraInfo with what went over the network, as Chrome's
//! network service reports them below the page (services/network/
//! url_loader.cc -> DevToolsObserver OnRawRequest / OnRawResponse: the
//! headers HTTP-network-or-cache fetch adds are THERE, not in
//! requestWillBeSent - Chrome's split, lane cdpr's G16). Each session with
//! Network enabled keeps the bodies (network_resources.zig). Holding
//! requests is fetch_interception.zig's.
//!
//! Only the window agent's fetches are reported: a worker's go to its worker
//! target in Chrome, and part 1 reports no worker targets (decision D10). Its
//! observer calls come on the worker's thread and are ignored here.
//!
//! Ids: a navigation's request is named by its navigation id, printed as
//! its loaderId (frames.loaderToken: Chrome's loaderId IS the navigation
//! request's requestId); any other request by a counter of the Browser's,
//! printed as Chrome prints a renderer's request ids ("<n>.<counter>"). A
//! request's loaderId is its document's, read from the ONE record the Page
//! domain reads too (frames.zig Frames: the navigation that committed the
//! document, or the id an initial about:blank was given) - never a second
//! record of it here (lane cdpr's G3: two loaderIds for one navigation, and
//! Playwright's goto answered null). It is read once, as the request starts
//! (`willSendRequest`), with its tab and frame: the request's later events
//! read those ids (`attributed`), never its client's Window again - a
//! request can end after its Window went (GH #111).

const std = @import("std");
const Allocator = std.mem.Allocator;
const fetch = @import("fetch");
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const runtime = @import("runtime");
const protocol = @import("protocol/root.zig");
const ids = @import("ids.zig");
const host_bridge = @import("host_bridge.zig");
const frames = @import("frames.zig");
const contexts = @import("contexts.zig");
const fetch_interception = @import("fetch_interception.zig");
const network_resources = @import("network_resources.zig");
const refusals = @import("refusals.zig");
const Failure = @import("failures.zig").Failure;
const log_domain = @import("domains/log.zig");
const issues = @import("issues.zig");
const BrowserSide = @import("browser_side.zig").BrowserSide;
const PageSession = @import("page_session.zig").PageSession;

const observer = fetch.network.observer;
const CacheBypass = observer.CacheBypass;
const InternalRequest = fetch.internal.InternalRequest;
const InternalResponse = fetch.internal.InternalResponse;
const N = protocol.Network;

// The event builders pages and workers share (network_events.zig).
const events = @import("network_events.zig");
const initiators = @import("initiators.zig");
const trace_events = @import("trace_events.zig");
const Head = events.Head;
const protocolOf = events.protocolOf;
const isStaticData = events.isStaticData;
const freeHeaders = events.freeHeaders;
const headerOf = events.headerOf;
const sortHeaders = events.sortHeaders;
const putHeader = events.putHeader;
const essence = events.essence;
const charsetOf = events.charsetOf;
const securityStateOf = events.securityStateOf;
const monotonicSeconds = events.monotonicSeconds;
const wallSeconds = events.wallSeconds;
pub const resourceTypeOf = events.resourceTypeOf;
const isDataUrl = events.isDataUrl;
const referrerPolicyOf = events.referrerPolicyOf;
const postBytesOf = events.postBytesOf;
pub const requestOf = events.requestOf;
const hostOf = events.hostOf;
const addressSpaceOf = events.addressSpaceOf;

const log = std.log.scoped(.devtools);
const TombstoneGuard = @import("infra").tombstones.TombstoneGuard;

/// The high bit marks a request id that is a counter, not a navigation id.
const counter_bit: u64 = 1 << 63;

/// An Attribution's ids, kept from `willSendRequest`: no pointer into the
/// client's realm.
pub const KeptAttribution = struct { tab: u64 = 0, frame: u64 = 0, loader: u64 = 0 };

/// What the observer keeps of one request while it is in flight.
pub const RequestInfo = struct {
    /// The sessions that hold it, and its interception job for each.
    asked: fetch_interception.Asked = .{},
    /// The browser sessions' clock its factory noted (fetch_interception.
    /// BrowserFetch): a navigation's as it started, a subresource's its
    /// document's (`State.clocks`). The browser sessions enabled before it
    /// reach it (F3c2d).
    fetch_clock: u64 = 0,
    /// Redirects followed so far (the interception id's second number).
    hop: u32 = 0,
    /// A redirect's response, from redirect_received to the next
    /// will_send_request.
    redirect: ?Head = null,
    /// Whether the redirect's response came over the network (an
    /// ExtraInfo was reported for it: requestWillBeSent's
    /// redirectHasExtraInfo).
    redirect_extra_info: bool = false,
    /// The current hop's response came over the network
    /// (responseReceivedExtraInfo went: responseReceived's hasExtraInfo).
    extra_info: bool = false,
    /// What the network has said of the current hop.
    answered: events.Answered = .{},
    /// responseReceived went; bytes that came before it (main fetch step
    /// 23's whole body) are announced with it.
    response_seen: bool = false,
    pending_data: u64 = 0,
    /// A session's blocked URLs refused it (`refusesRequest`).
    refused: bool = false,
    /// The bytes of its body so far.
    received: u64 = 0,
    /// Whom the request is for, as `willSendRequest` attributed it while
    /// its client stood (`attributed`).
    who: KeptAttribution = .{},

    fn deinit(self: *RequestInfo, allocator: Allocator) void {
        if (self.redirect) |*r| r.deinit(allocator);
        self.redirect = null;
        self.asked.deinit(allocator);
        self.answered.forget(allocator);
    }
};

/// What the observer keeps of a Browser, on its window thread.
pub const State = struct {
    next_request: u64 = 1,
    /// Navigation id -> the navigable it navigates (`started` milestones):
    /// which frame a navigation request is for.
    navigations: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    /// Requests in flight, by id. A frame's network idleness is the
    /// engine's (the Browser's count and detector, src/browser/
    /// network_idleness.zig; GitHub #529): DevTools only reads it.
    requests: std.AutoHashMapUnmanaged(u64, RequestInfo) = .empty,
    /// Each navigable's document's factory clock (fetch_interception.
    /// clockNow): noted at its commit and when a session on its tab enables
    /// or disables Fetch (fetch_interception.remakeFactories) - Chrome makes a
    /// frame's URLLoaderFactory then, and asks the browser sessions' Fetch
    /// handlers whether to proxy it (devtools_instrumentation.cc
    /// WillCreateURLLoaderFactoryParams). Gone with its navigable.
    clocks: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    /// The tab of each WebSocket that is open, by its id, which is a request's.
    web_sockets: std.AutoArrayHashMapUnmanaged(u64, u64) = .empty,
    /// Each map's tombstones, bounded: their keys - navigations, requests,
    /// frames - come and go for as long as the remote end is on the Browser
    /// (infra.tombstones.TombstoneGuard; tools/lint_tombstones.zig).
    navigations_guard: TombstoneGuard = .{},
    requests_guard: TombstoneGuard = .{},
    clocks_guard: TombstoneGuard = .{},

    pub fn deinit(self: *State, allocator: Allocator) void {
        self.clocks.deinit(allocator);
        self.web_sockets.deinit(allocator);
        self.navigations.deinit(allocator);
        var it = self.requests.valueIterator();
        while (it.next()) |r| r.deinit(allocator);
        self.requests.deinit(allocator);
    }
};

/// The request's record, while it is in flight.
pub fn requestInfo(side: *BrowserSide, request_id: u64) ?*RequestInfo {
    return side.fetch_state.requests.getPtr(request_id);
}

/// The request is over: its record goes.
fn endRequest(side: *BrowserSide, request_id: u64) void {
    const state = &side.fetch_state;
    fetch_interception.forget(side, request_id);
    var removed = state.requests.fetchRemove(request_id) orelse return;
    state.requests_guard.noteRemoval(&state.requests);
    removed.value.deinit(side.allocator);
    // A navigation's request (its id is the navigation's): nothing of it
    // is looked up again, whether its document committed already (a body
    // that outlived the commit, `settleNavigation`) or will.
    if (request_id & counter_bit == 0) forgetNavigation(state, request_id);
}

/// The Observer for `side`'s network context.
pub fn observerFor(side: *BrowserSide) observer.Observer {
    return .{
        .context = side,
        .will_send_request = willSendRequest,
        .redirect_received = redirectReceived,
        .served_from_cache = servedFromCache,
        .hears_details = hearsDetails,
        .watches = watches,
        .hears_preflight = hearsPreflight,
        .request_sent = requestSent,
        .response_head_received = responseHeadReceived,
        .response_received = responseReceived,
        .data_received = dataReceived,
        .event_source_message = eventSourceMessage,
        .loading_finished = loadingFinished,
        .loading_failed = loadingFailed,
        .intercept_request = fetch_interception.interceptRequest,
        .may_hold = mayHold,
        .intercept_response = fetch_interception.interceptResponse,
        .intercept_auth = fetch_interception.interceptAuth,
        .interception_dropped = fetch_interception.interceptionDropped,
        .bypass_cache = bypassCache,
        .bypass_service_worker = bypassServiceWorker,
        .refuses_request = refusesRequest,
        .decides_requests = fetch_interception.decidesRequests,
        .web_socket = webSocket,
    };
}

/// The side an observer call is for, on the window agent's thread only
/// (decision D10).
pub fn sideOf(context: *anyopaque) ?*BrowserSide {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    if (!side.host.isBrowserThread()) return null;
    return side;
}

// ----------------------------------------------------------------------------
// Milestones: which navigable a navigation is, which navigation a document's
// ----------------------------------------------------------------------------

/// BrowserSide's fan-out hands every milestone here first.
pub fn onMilestone(side: *BrowserSide, milestone: *const host_bridge.Milestone) void {
    const state = &side.fetch_state;
    switch (milestone.event) {
        .started => if (milestone.navigation_id != 0) {
            state.navigations_guard.beforeInsert(&state.navigations);
            state.navigations.put(side.allocator, milestone.navigation_id, milestone.navigable_id) catch {};
        },
        .committed => |c| {
            // Its document's factories are made: the browser sessions enabled
            // by now reach its requests (F3c2d).
            noteFactories(side, milestone.navigable_id, fetch_interception.clockNow(side));
            // The document's loader id and its page's inspector group, in the
            // record the Page domain and contexts.zig read (frames.zig):
            // noted here, once, as this hears the milestone before any
            // handler, so a subresource fetch of the new document finds it
            // whether or not a session has Page on. And the execution
            // contexts of the document that a frame left go first, as in
            // Chrome.
            if (side.browser) |b| if (frames.of(b)) |f| {
                const left = f.noteCommitted(milestone.navigable_id, frames.isTab(b.scope, milestone.navigable_id), milestone.navigation_id, c);
                if (left) |context| contexts.forgetDocument(side, milestone.navigable_id, context);
            };
            settleNavigation(state, milestone.navigation_id);
        },
        .aborted => settleNavigation(state, milestone.navigation_id),
        .navigable_destroyed => if (state.clocks.remove(milestone.navigable_id)) state.clocks_guard.noteRemoval(&state.clocks),
        else => {},
    }
}

/// `navigable`'s document's factories were made when the browser sessions'
/// clock read `clock` (its commit, fetch_interception.remakeFactories).
pub fn noteFactories(side: *BrowserSide, navigable: u64, clock: u64) void {
    const state = &side.fetch_state;
    state.clocks_guard.beforeInsert(&state.clocks);
    state.clocks.put(side.allocator, navigable, clock) catch {};
}

/// Whether a session of `tab` has Network enabled: a request of the tab then
/// has a Network requestId (a browser session's Fetch.requestPaused names it
/// as networkId).
pub fn networkWatched(side: *BrowserSide, tab: u64) bool {
    return !sessionsWith(side, tab, "Network").isEmpty();
}

/// The navigation committed or was aborted: its navigable stops being
/// looked up - unless its request is still in flight. A document commits
/// at its response's head, so a streamed document's body (React's SSR,
/// Next.js) still arrives after the commit, and its dataReceived and
/// loadingFinished find their frame through this entry (`attribute`): it
/// goes with the request then (`endRequest`). It went at the commit, so
/// a document whose body outlived the commit never reported its end -
/// Playwright's page.goto(waitUntil: 'networkidle') waited on it forever
/// (lane tpf, React's compiler playground; Chrome reports the document's
/// loadingFinished when its body ends).
fn settleNavigation(state: *State, navigation_id: u64) void {
    if (state.requests.contains(navigation_id)) return;
    forgetNavigation(state, navigation_id);
}

fn forgetNavigation(state: *State, navigation_id: u64) void {
    if (state.navigations.remove(navigation_id)) state.navigations_guard.noteRemoval(&state.navigations);
}

/// Whom a request is for: its tab, frame and document's loader, and the
/// document whose fetch it is (null for a navigation request, whose
/// documentURL is its own URL).
pub const Attribution = struct {
    tab: u64,
    frame: u64,
    loader: u64,
    document: ?*runtime.Instance,
};

pub fn attribute(side: *BrowserSide, request: *const InternalRequest) ?Attribution {
    const navigables = dom.browser_state.existingNavigablesIn(side.browser.?.scope) orelse return null;
    if (request.navigation_id != 0) {
        const navigable_id = side.fetch_state.navigations.get(request.navigation_id) orelse return null;
        const bc = navigables.byId(navigable_id) orelse return null;
        return .{ .tab = bc.getTop().id, .frame = bc.id, .loader = request.navigation_id, .document = null };
    }
    // A page's request: the Window standing in for its navigable (a request
    // fetched away from every Window has none: a navigation's is attributed
    // above, by its navigation).
    const window_ptr = switch (request.traversable_for_user_prompts) {
        .traversable => |t| t.window orelse return null,
        else => return null,
    };
    const window: *runtime.Instance = @ptrCast(@alignCast(window_ptr));
    const bc = dom.browser_state.browsingContextOf(window) orelse return null;
    // The document's loader id: the Page domain's record (Frames.loaderOf -
    // an initial about:blank's own id included), the one source.
    const loader: u64 = if (frames.of(side.browser.?)) |f| f.loaderOf(bc) else 0;
    return .{ .tab = bc.getTop().id, .frame = bc.id, .loader = loader, .document = frames.documentOf(bc) };
}

/// Whom the request of a hyperlink's download is for (html.downloads), which has no Window,
/// for it goes on when its page has gone: its tab, by its main frame. Fetch's sessions on
/// the tab hold it, as in Chrome 160, where a client answers one in the server's place
/// (Fetch.fulfillRequest) and no Network event tells of it
/// (wpt-results/lanes/cmds1/evidence/downloads/downloads2-chrome160.txt,
/// downloads3-chrome160.txt).
pub fn downloadOf(side: *BrowserSide, request: *const InternalRequest) ?Attribution {
    if (request.initiator != .download) return null;
    const tab = switch (request.traversable_for_user_prompts) {
        .traversable => |traversable| traversable.tab,
        else => return null,
    };
    const navigables = dom.browser_state.existingNavigablesIn(side.browser.?.scope) orelse return null;
    const bc = navigables.byId(tab) orelse return null;
    return .{ .tab = tab, .frame = tab, .loader = if (frames.of(side.browser.?)) |f| f.loaderOf(bc) else 0, .document = null };
}

/// Whom `request` is for, as `willSendRequest` attributed it - the one
/// observer call that reads its client's Window, while the Window stands
/// (bypass_cache too, just before it). Every later call reads what it kept:
/// a request may end after its Window went (a keepalive request; any request
/// before GH #111's fix, whose end read the freed Window here). Blink keeps
/// a request's loader id from its start the same way (InspectorNetworkAgent::
/// WillSendRequest -> NetworkResourcesData::ResourceCreated,
/// third_party/blink/renderer/core/inspector/network_resources_data.cc;
/// Chromium 157.0.8103.78, BSD-3: the design). A request never attributed
/// has nothing kept: a navigation's is looked up again by its navigation id,
/// which reads no Window; any other is no request of a page's.
pub fn attributed(side: *BrowserSide, request: *const InternalRequest) ?Attribution {
    // Fetch's sessions alone hear of a hyperlink's download (`downloadOf`).
    if (request.initiator == .download) return null;
    if (side.fetch_state.requests.getPtr(request.request_id)) |info| {
        return .{ .tab = info.who.tab, .frame = info.who.frame, .loader = info.who.loader, .document = null };
    }
    if (request.navigation_id != 0) return attribute(side, request);
    return null;
}

/// The request's documentURL (Network.requestWillBeSent): a navigation
/// request's own URL, else its document's.
fn documentUrlOf(arena: Allocator, who: Attribution, request: *const InternalRequest) []const u8 {
    const document = who.document orelse return request.currentUrl();
    return frames.documentUrl(arena, document) catch "";
}

/// What the page reads the script or the style sheet in that `request` is for,
/// where that names no encoding (body_text.zig Source.page): a classic script's
/// is its element's or its document's, and a module's UTF-8. Null for any other
/// request.
fn pageEncodingOf(request: *const InternalRequest) ?@import("body_text.zig").Encoding {
    return switch (events.resourceTypeOf(request)) {
        .Script => request.no_cors_javascript_fallback_encoding,
        .Stylesheet => request.environment_encoding orelse html.parser.encoding_sniffing.utf_8,
        else => null,
    };
}

/// The Network.RequestId text of `id`, as `session` (any session of the
/// Browser) prints it: a navigation request's is its loaderId
/// (frames.loaderToken - Chrome's loaderId IS the navigation request's
/// requestId), any other a counter in Chrome's "<n>.<counter>" form.
pub fn requestIdText(session: *const PageSession, id: u64, buffer: *[48]u8) []const u8 {
    return requestIdTextFor(session.side.?.own_token, id, buffer);
}

/// requestIdText from the Browser's own token alone (the Log entries'
/// call sites hold the BrowserSide, not a session).
pub fn requestIdTextFor(own_token: u64, id: u64, buffer: *[48]u8) []const u8 {
    if (id & counter_bit != 0) {
        return std.fmt.bufPrint(buffer, "{d}.{d}", .{ own_token % 100000, id & ~counter_bit }) catch "";
    }
    const token = frames.loaderTokenOf(own_token, id);
    @memcpy(buffer[0..32], token.slice());
    return buffer[0..32];
}

/// The request id a Network.RequestId names for `session`, if it is one
/// `requestIdText` could have printed.
pub fn parseRequestId(session: *const PageSession, text: []const u8) ?u64 {
    const side = session.side orelse return null;
    if (std.mem.indexOfScalar(u8, text, '.')) |dot| {
        const prefix = std.fmt.parseInt(u64, text[0..dot], 10) catch return null;
        if (prefix != side.own_token % 100000) return null;
        const counter = std.fmt.parseInt(u64, text[dot + 1 ..], 10) catch return null;
        if (counter & counter_bit != 0) return null;
        return counter | counter_bit;
    }
    const ref = ids.parseFrameId(text) orelse return null;
    if (ref.browser_token != side.own_token) return null;
    // A loader token is frames.loaderToken's, its flag bit set: the id is
    // the one whose token this is.
    const candidate = ref.navigable_id & ~counter_bit;
    if (!frames.loaderToken(session, candidate).eql(text)) return null;
    return candidate;
}

fn loaderText(session: *const PageSession, loader: u64, buffer: *[32]u8) []const u8 {
    buffer.* = frames.loaderToken(session, loader).text;
    return buffer;
}

/// The attached sessions of `tab` whose domain `field` is on, one after another. (What they are told is sent later: none leaves its list meanwhile.)
fn SessionsWith(comptime field: []const u8) type {
    return struct {
        rest: []const *PageSession,
        tab: u64,

        pub fn next(self: *@This()) ?*PageSession {
            while (self.rest.len > 0) {
                const session = self.rest[0];
                self.rest = self.rest[1..];
                if (session.tab == self.tab and @field(session.states, field).enabled) return session;
            }
            return null;
        }

        pub fn isEmpty(self: @This()) bool {
            var others = self;
            return others.next() == null;
        }
    };
}

fn sessionsWith(side: *BrowserSide, tab: u64, comptime field: []const u8) SessionsWith(field) {
    return .{ .rest = side.sessions.items, .tab = tab };
}

/// The Browser's thread: an event a dedicated worker's request made on the
/// worker's thread (worker_fetch_observer.zig's ExtraInfo), its params
/// encoded, for its page's tab's sessions with Network enabled - Chrome
/// attributes a dedicated worker's raw request and response to its page
/// (tmp/probes/cdpworker1/result-chrome-4.txt). A tab with none hears
/// nothing.
pub fn emitToTab(side: *BrowserSide, tab: u64, method: []const u8, params_json: []const u8) void {
    var sessions = sessionsWith(side, tab, "Network");
    while (sessions.next()) |s| {
        if (s.isGone()) continue;
        const message = @import("json_rpc.zig").encodeRawEvent(s.link.allocator, method, params_json, s.link.sessionId()) catch continue;
        s.link.send(message);
    }
}

// ----------------------------------------------------------------------------
// The observer's calls
// ----------------------------------------------------------------------------

fn willSendRequest(context: *anyopaque, request: *const InternalRequest) u64 {
    const side = sideOf(context) orelse return 0;
    const state = &side.fetch_state;
    const id = if (request.request_id != 0)
        request.request_id
    else if (request.navigation_id != 0)
        request.navigation_id
    else blk: {
        const n = state.next_request;
        state.next_request += 1;
        break :blk n | counter_bit;
    };
    const who = attribute(side, request) orelse downloadOf(side, request) orelse return id;
    state.requests_guard.beforeInsert(&state.requests);
    const entry = state.requests.getOrPut(side.allocator, id) catch return id;
    if (!entry.found_existing) {
        entry.value_ptr.* = .{};
        // The factory it goes through: a navigation's, made as it starts; a
        // subresource's, its document's (F3c2d).
        entry.value_ptr.fetch_clock = if (request.navigation_id != 0) fetch_interception.clockNow(side) else state.clocks.get(who.frame) orelse 0;
    }
    const info = entry.value_ptr;
    info.who = .{ .tab = who.tab, .frame = who.frame, .loader = who.loader };
    // A redirect's next hop: its response goes with this event.
    var redirect = info.redirect;
    info.redirect = null;
    defer if (redirect) |*r| r.deinit(side.allocator);
    const redirect_extra_info = info.redirect_extra_info;
    info.redirect_extra_info = false;
    info.extra_info = false;
    info.response_seen = false;
    info.pending_data = 0;
    info.answered.begins(side.allocator);
    if (request.initiator == .download) return id;
    info.received = 0;
    if (request.preflight_of == null) trace_events.requestStarts(side, request, id, who.frame);

    var sessions = sessionsWith(side, who.tab, "Network");
    if (sessions.isEmpty()) return id;

    var arena_state = std.heap.ArenaAllocator.init(side.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const post_bytes = postBytesOf(request);
    var id_buffer: [48]u8 = undefined;
    if (request.preflight_of) |main| {
        var main_buffer: [48]u8 = undefined;
        while (sessions.next()) |s| s.emit(N.requestWillBeSent, events.preflightWillBeSent(arena, request, requestIdText(s, id, &id_buffer), requestIdText(s, main, &main_buffer)) catch continue);
        return id;
    }
    var loader_buffer: [32]u8 = undefined;
    var frame_buffer: [32]u8 = ids.frameId(side.token, who.frame).text;
    const document_url = documentUrlOf(arena, who, request);
    const page_encoding = pageEncodingOf(request);
    const initiator = initiators.ofPage(side, arena, who, request, document_url, redirect != null);
    while (sessions.next()) |s| {
        // The session keeps the request's record (its post data) for
        // getRequestPostData and its body to come.
        if (s.states.Network.resources) |*res| res.requestWillBeSent(id, who.loader, post_bytes, page_encoding) catch {};
        const n_request = requestOf(arena, request, s.states.Network.max_post_data_size) catch continue;
        s.emit(N.requestWillBeSent, .{
            .requestId = requestIdText(s, id, &id_buffer),
            .loaderId = loaderText(s, who.loader, &loader_buffer),
            .documentURL = document_url,
            .request = n_request,
            .timestamp = monotonicSeconds(),
            .wallTime = wallSeconds(),
            .initiator = initiator,
            .redirectHasExtraInfo = redirect_extra_info,
            .redirectResponse = if (redirect) |*r| r.toResponse() else null,
            .type = resourceTypeOf(request),
            .frameId = &frame_buffer,
            .hasUserGesture = request.user_activation,
        });
    }
    return id;
}

fn redirectReceived(context: *anyopaque, request: *const InternalRequest, response: *const InternalResponse) void {
    const side = sideOf(context) orelse return;
    const info = requestInfo(side, request.request_id) orelse return;
    var head = Head.of(side.allocator, response) catch return;
    info.answered.giveTo(&head);
    if (info.redirect) |*old| old.deinit(side.allocator);
    info.redirect = head;
    info.redirect_extra_info = info.extra_info;
    // The next hop is a new interception id's ("interception-job-<n>.<hop>").
    info.hop += 1;
}

fn servedFromCache(context: *anyopaque, request: *const InternalRequest) void {
    const side = sideOf(context) orelse return;
    const who = attributed(side, request) orelse return;
    var id_buffer: [48]u8 = undefined;
    var sessions = sessionsWith(side, who.tab, "Network");
    while (sessions.next()) |s| {
        s.emit(N.requestServedFromCache, .{ .requestId = requestIdText(s, request.request_id, &id_buffer) });
    }
}

/// Whether a session of the request's tab hears of its answer (`Network.responseReceived`, `securityDetails`; of its
/// `responseReceivedExtraInfo`, `headersText`).
fn hearsDetails(context: *anyopaque, request: *const InternalRequest) bool {
    const side = sideOf(context) orelse return false;
    const who = attributed(side, request) orelse return false;
    return !sessionsWith(side, who.tab, "Network").isEmpty();
}

/// In a page's process the browser's says the two ExtraInfo events, which has the cookies
/// (remote_renderer.zig `NetworkTold`): for whom, and of which request.
fn mayHold(context: *anyopaque, _: *const InternalRequest) bool {
    return fetch_interception.mayHold(sideOf(context) orelse return false);
}

fn watches(context: *anyopaque, request: *const InternalRequest) ?fetch.network.NetworkRequest.Watched {
    const side = sideOf(context) orelse return null;
    const who = attributed(side, request) orelse return null;
    if (sessionsWith(side, who.tab, "Network").isEmpty()) return null;
    return .{ .request = request.request_id, .tab = who.tab, .worker = 0 };
}

fn hearsPreflight(context: *anyopaque, request: *const InternalRequest) bool {
    const side = sideOf(context) orelse return false;
    return fetch_interception.mayHold(side) or watches(context, request) != null;
}

/// Whether the browser's process says what goes over the network (`watches`).
pub fn isToldElsewhere(request: *const InternalRequest) bool {
    const network = request.network orelse return false;
    return network.channel != null;
}

/// Network.requestWillBeSentExtraInfo: the headers as they go over the
/// network - what HTTP-network-or-cache fetch added (User-Agent,
/// Accept-Encoding, Accept-Language, Referer, Origin, Sec-Fetch-*, Cookie)
/// and the Host the transfer sends - as Chrome's network service reports
/// them (DevToolsObserver::OnRawRequest; associatedCookies empty: the
/// Cookie header carries them).
fn requestSent(context: *anyopaque, request: *const InternalRequest, network_request: *const fetch.network.NetworkRequest) void {
    const side = sideOf(context) orelse return;
    if (requestInfo(side, request.request_id)) |info| info.answered.goes(side.allocator);
    if (isToldElsewhere(request)) return;
    const who = attributed(side, request) orelse return;
    var sessions = sessionsWith(side, who.tab, "Network");
    if (sessions.isEmpty()) return;
    var arena_state = std.heap.ArenaAllocator.init(side.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var headers: std.json.ObjectMap = .empty;
    for (network_request.headers) |h| putHeader(arena, &headers, h.name, h.value) catch return;
    if (headerOf(&headers, "host") == null) if (hostOf(network_request.url)) |host| putHeader(arena, &headers, "Host", host) catch return;
    sortHeaders(&headers);
    var id_buffer: [48]u8 = undefined;
    while (sessions.next()) |s| {
        s.emit(N.requestWillBeSentExtraInfo, .{
            .requestId = requestIdText(s, request.request_id, &id_buffer),
            .associatedCookies = &.{},
            .headers = .{ .object = headers },
            .connectTiming = .{ .requestTime = monotonicSeconds() },
        });
    }
}

/// Network.responseReceivedExtraInfo: the network's head as it came
/// (DevToolsObserver::OnRawResponse).
fn responseHeadReceived(context: *anyopaque, request: *const InternalRequest, network_response: *const fetch.network.NetworkResponse) void {
    const side = sideOf(context) orelse return;
    const who = attributed(side, request) orelse return;
    if (requestInfo(side, request.request_id)) |info| {
        info.extra_info = true;
        info.answered.comes(side.allocator, network_response);
    }
    if (isToldElsewhere(request)) return;
    var sessions = sessionsWith(side, who.tab, "Network");
    if (sessions.isEmpty()) return;
    var arena_state = std.heap.ArenaAllocator.init(side.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var headers: std.json.ObjectMap = .empty;
    for (network_response.headers) |h| putHeader(arena, &headers, h.name, h.value) catch return;
    sortHeaders(&headers);
    const headers_text = events.headersText(arena, network_response) catch return;
    var id_buffer: [48]u8 = undefined;
    while (sessions.next()) |s| {
        s.emit(N.responseReceivedExtraInfo, .{
            .requestId = requestIdText(s, request.request_id, &id_buffer),
            .blockedCookies = &.{},
            .headers = .{ .object = headers },
            .resourceIPAddressSpace = addressSpaceOf(network_response.address_space),
            .statusCode = network_response.status,
            .headersText = headers_text,
        });
    }
}

/// Whether `request` was for an icon that is not there, and a client of the
/// server's has been told so already (GitHub #1678). Each browser context asks
/// for it itself, so that no site can tell two of them for one browser's
/// (fetch.network.MissingIcons). Chrome 160 asks once for all of them, and so
/// tells its clients once: a test suite, which has a context for each test, is
/// told by the first alone. A reload past the cache tells it again.
fn iconToldOf(side: *BrowserSide, request: *const InternalRequest, status: u16) bool {
    if (!request.is_favicon or !fetch.network.MissingIcons.notThere(status)) return false;
    const again = request.cache_mode == .reload;
    // (In a page's process the browser's asks `iconTold`: the client is that one's.)
    if (request.network) |network| if (network.channel) |channel| return channel.askOfIcon(if (again) .tells_again else .tells, "", request.currentUrl());
    return iconTold(side, request.currentUrl(), again);
}

/// Whether a client of `side`'s server has been told that the icon at `url` is not there; from now
/// on one has. `again`: forget who was. Any thread.
pub fn iconTold(side: *BrowserSide, url: []const u8, again: bool) bool {
    const door = side.worker_door orelse return false;
    const told = &door.browser_fetch.icons_told;
    if (again) told.forget("", url);
    return told.note("", url);
}

fn responseReceived(context: *anyopaque, request: *const InternalRequest, response: *const InternalResponse) void {
    const side = sideOf(context) orelse return;
    const who = attributed(side, request) orelse return;
    // Log.entryAdded "Failed to load resource: the server responded with a
    // status of N (text)" for the tab's Log sessions (lane cdph's
    // domains/log.zig; Blink's ResourceLoadObserverForFrame::
    // DidReceiveResponse, status >= 400) - whether or not Network is on. Of a
    // CORS preflight Blink hears nothing: what comes of the request it is for
    // says it.
    const preflight = request.preflight_of != null;
    if (response.status >= 400 and !preflight and !iconToldOf(side, request, response.status)) {
        var log_id_buffer: [48]u8 = undefined;
        log_domain.errorResponse(side, who.tab, request.currentUrl(), requestIdTextFor(side.own_token, request.request_id, &log_id_buffer), response.status, response.status_message);
    }
    const info = requestInfo(side, request.request_id);
    var sessions = sessionsWith(side, who.tab, "Network");
    if (info) |i| i.response_seen = true;
    const is_traced = !preflight and trace_events.wantsResponse(side);
    if (sessions.isEmpty() and !is_traced) return;
    var head = Head.answering(side.allocator, request, response) catch return;
    defer head.deinit(side.allocator);
    if (info) |i| i.answered.giveTo(&head);
    if (is_traced) trace_events.responded(side, request.request_id, who.frame, &head);
    var id_buffer: [48]u8 = undefined;
    var loader_buffer: [32]u8 = undefined;
    var frame_buffer: [32]u8 = ids.frameId(side.token, who.frame).text;
    const has_extra_info = if (info) |i| i.extra_info else false;
    const pending = if (info) |i| i.pending_data else 0;
    if (info) |i| i.pending_data = 0;
    const static_data = isStaticData(request);
    while (sessions.next()) |s| {
        if (!preflight) if (s.states.Network.resources) |*res| res.responseReceived(request.request_id, head.mime_type, head.charset) catch {};
        const request_id = requestIdText(s, request.request_id, &id_buffer);
        if (static_data) s.emit(N.requestServedFromCache, .{ .requestId = request_id });
        s.emit(N.responseReceived, .{
            .requestId = request_id,
            .loaderId = if (preflight) "" else loaderText(s, who.loader, &loader_buffer),
            .timestamp = monotonicSeconds(),
            .type = events.answeredTypeOf(request),
            .response = head.toResponse(),
            .hasExtraInfo = has_extra_info,
            .frameId = if (preflight) null else &frame_buffer,
        });
        // Bytes that came before it (a body fetch waited for whole).
        if (pending > 0) s.emit(N.dataReceived, .{ .requestId = request_id, .timestamp = monotonicSeconds(), .dataLength = @intCast(pending), .encodedDataLength = 0 });
    }
}

/// More of a response's body: every Network session keeps it (within its
/// limits) and hears Network.dataReceived - Blink's DidReceiveData (its
/// encodedDataLength is 0 there: the encoded size comes with
/// loadingFinished).
fn dataReceived(context: *anyopaque, request: *const InternalRequest, bytes: []const u8) void {
    const side = sideOf(context) orelse return;
    const who = attributed(side, request) orelse return;
    const info = requestInfo(side, request.request_id);
    const announce = if (info) |i| i.response_seen else true;
    if (!announce) info.?.pending_data += bytes.len;
    if (info) |i| i.received += bytes.len;
    trace_events.received(side, request.request_id, who.frame, bytes.len);
    var id_buffer: [48]u8 = undefined;
    var sessions = sessionsWith(side, who.tab, "Network");
    while (sessions.next()) |s| {
        if (s.states.Network.resources) |*res| res.addData(request.request_id, bytes);
        if (!announce) continue;
        const told = if (s.states.Network.resources) |*res| res.told(request.request_id, bytes) else null;
        defer if (told) |text| s.states.Network.resources.?.allocator.free(text);
        s.emit(N.dataReceived, .{
            .requestId = requestIdText(s, request.request_id, &id_buffer),
            .timestamp = monotonicSeconds(),
            .dataLength = @intCast(bytes.len),
            .encodedDataLength = 0,
            .data = told,
        });
    }
}

/// Network.eventSourceMessageReceived, for each message of a page's
/// EventSource, whose Window stands: the connection's request may be over.
fn eventSourceMessage(context: *anyopaque, request: *const InternalRequest, message: *const observer.EventSourceMessage) void {
    const side = sideOf(context) orelse return;
    const who = attribute(side, request) orelse return;
    var id_buffer: [48]u8 = undefined;
    var sessions = sessionsWith(side, who.tab, "Network");
    while (sessions.next()) |s| {
        s.emit(N.eventSourceMessageReceived, events.messageReceived(requestIdText(s, message.request_id, &id_buffer), message));
    }
}

fn loadingFinished(context: *anyopaque, request: *const InternalRequest, encoded_length: u64) void {
    const side = sideOf(context) orelse return;
    const who = attributed(side, request) orelse return endRequest(side, request.request_id);
    const info = requestInfo(side, request.request_id);
    const came = if (info) |i| i.answered.total(encoded_length) else encoded_length;
    trace_events.finished(side, request.request_id, false, came, if (info) |i| i.received else 0);
    endRequest(side, request.request_id);
    var id_buffer: [48]u8 = undefined;
    // Served from Blink's memory cache: nothing came over any wire.
    const reported_length: u64 = if (isStaticData(request)) 0 else came;
    var sessions = sessionsWith(side, who.tab, "Network");
    while (sessions.next()) |s| {
        if (s.states.Network.resources) |*res| res.finished(request.request_id);
        s.emit(N.loadingFinished, .{
            .requestId = requestIdText(s, request.request_id, &id_buffer),
            .timestamp = monotonicSeconds(),
            .encodedDataLength = @floatFromInt(reported_length),
        });
    }
}

fn loadingFailed(context: *anyopaque, request: *const InternalRequest, error_text: []const u8, canceled: bool) void {
    const side = sideOf(context) orelse return;
    const who = attributed(side, request) orelse {
        endRequest(side, request.request_id);
        return;
    };
    const refused = if (requestInfo(side, request.request_id)) |info| info.refused else false;
    trace_events.finished(side, request.request_id, true, 0, 0);
    endRequest(side, request.request_id);
    var arena_state: std.heap.ArenaAllocator = .init(side.allocator);
    defer arena_state.deinit();
    const page = if (request.refusal != null) pageUrlOf(arena_state.allocator(), side, who.frame) else "";
    const refusal: ?refusals.Told = if (canceled or request.preflight_of != null) null else refusals.of(arena_state.allocator(), request, page) catch null;
    const failure: Failure = .of(request, error_text, canceled, refused, refusal);
    if (refusal) |told| if (told.said) |said| log_domain.refused(side, who.tab, said, page);
    var id_buffer: [48]u8 = undefined;
    if (failure.blocked) |why| issues.blockedByResponse(side, who.tab, who.frame, requestIdTextFor(side.own_token, request.request_id, &id_buffer), request.currentUrl(), why);
    var sessions = sessionsWith(side, who.tab, "Network");
    while (sessions.next()) |s| {
        if (s.states.Network.resources) |*res| res.hasFailed(request.request_id);
        s.emit(N.loadingFailed, .{
            .requestId = requestIdText(s, request.request_id, &id_buffer),
            .timestamp = monotonicSeconds(),
            .type = events.answeredTypeOf(request),
            .errorText = failure.error_text,
            .canceled = failure.canceled,
            .blockedReason = failure.blocked,
            .corsErrorStatus = if (refusal) |told| told.cors else null,
        });
    }
    if (failure.logged) log_domain.loadingFailed(side, who.tab, request.currentUrl(), requestIdTextFor(side.own_token, request.request_id, &id_buffer), failure.error_text, if (refusal) |told| told.cors != null else false);
}

/// The URL of the document that navigable `frame` shows, in `arena`; "" for
/// none.
pub fn pageUrlOf(arena: Allocator, side: *BrowserSide, frame: u64) []const u8 {
    const navigables = dom.browser_state.existingNavigablesIn(side.browser.?.scope) orelse return "";
    const document = frames.documentOf(navigables.byId(frame) orelse return "") orelse return "";
    return frames.documentUrl(arena, document) catch "";
}

/// Network.setCacheDisabled: a tab whose session disabled the cache sends
/// its requests past the HTTP cache.
fn bypassCache(context: *anyopaque, request: *const InternalRequest) CacheBypass {
    const side = sideOf(context) orelse return .none;
    const who = attribute(side, request) orelse return .none;
    for (side.sessions.items) |s| {
        if (s.tab == who.tab and s.states.Network.enabled and s.states.Network.cache_disabled) return .no_store;
    }
    return .none;
}

/// Network.setBypassServiceWorker: a request of a tab one of whose sessions
/// asked for it goes to the network, a navigation's and a frame's too, whose
/// documents have no controller then (Chrome's NetworkHandler::ApplyOverrides
/// and Blink's InspectorNetworkAgent::PrepareRequest).
fn bypassServiceWorker(context: *anyopaque, request: *const InternalRequest) bool {
    const side = sideOf(context) orelse return false;
    const tab = if (attribute(side, request)) |who| who.tab else switch (request.traversable_for_user_prompts) {
        // A worker's script, which its thread fetches.
        .traversable => |traversable| traversable.tab,
        else => return false,
    };
    for (side.sessions.items) |s| {
        if (s.tab == tab and s.states.Network.enabled and s.states.Network.bypass_service_worker) return true;
    }
    return false;
}

/// Network.setBlockedURLs: whether a session of the request's tab with
/// Network enabled refuses its URL. Never a navigation's, a frame's neither:
/// Chrome's browser process makes those, and asks no page session's list
/// (probed, GitHub #706). A worker's requests are its own sessions' to
/// refuse (worker_fetch_observer.zig).
fn refusesRequest(context: *anyopaque, request: *const InternalRequest) bool {
    const side = sideOf(context) orelse return false;
    if (request.navigation_id != 0 or request.mode == .navigate) return false;
    // One that nobody was told of is a page's connection ahead of its requests (fetch/algorithms/early_connection.zig), asked for by a Window that stands.
    const who = attributed(side, request) orelse if (request.request_id == 0) attribute(side, request) orelse return false else return false;
    for (side.sessions.items) |s| {
        const state = &s.states.Network;
        if (s.tab != who.tab or !state.enabled) continue;
        if (!state.blocked.refuses(side.allocator, request.currentUrl())) continue;
        if (requestInfo(side, request.request_id)) |info| info.refused = true;
        return true;
    }
    return false;
}

test "charsetOf reads a Content-Type's charset parameter" {
    try std.testing.expectEqualStrings("utf-8", charsetOf("text/html; charset=utf-8"));
    try std.testing.expectEqualStrings("ISO-8859-1", charsetOf("text/plain;charset=\"ISO-8859-1\""));
    try std.testing.expectEqualStrings("", charsetOf("image/png"));
}

test "hostOf is a URL's host and port" {
    try std.testing.expectEqualStrings("localhost:8004", hostOf("http://localhost:8004/x?y").?);
    try std.testing.expectEqualStrings("a.test", hostOf("https://u:p@a.test#f").?);
    try std.testing.expect(hostOf("about:blank") == null);
}

test "addressSpaceOf: loopback, the local network, public, and nobody knows" {
    try std.testing.expectEqual(N.IPAddressSpace.Loopback, addressSpaceOf(.loopback));
    try std.testing.expectEqual(N.IPAddressSpace.Local, addressSpaceOf(.local));
    try std.testing.expectEqual(N.IPAddressSpace.Public, addressSpaceOf(.public));
    try std.testing.expectEqual(N.IPAddressSpace.Unknown, addressSpaceOf(null));
}

/// Of a WebSocket that the Window `global` made (websocket_events.zig). Whose it is, is asked once, while the Window stands: its
/// end may come after that has gone.
fn webSocket(context: *anyopaque, id: u64, global: *anyopaque, event: observer.WebSocketEvent) u64 {
    const side = sideOf(context) orelse return id;
    const state = &side.fetch_state;
    var named = id;
    if (id == 0) {
        const bc = dom.browser_state.browsingContextOf(@ptrCast(@alignCast(global))) orelse return 0;
        named = state.next_request | counter_bit;
        state.web_sockets.put(side.allocator, named, bc.getTop().id) catch return 0;
        state.next_request += 1;
    }
    const tab = state.web_sockets.get(named) orelse return named;
    if (event == .closed) _ = state.web_sockets.swapRemove(named);
    var id_buffer: [48]u8 = undefined;
    @import("websocket_events.zig").tell(side.allocator, sessionsWith(side, tab, "Network"), requestIdTextFor(side.own_token, named, &id_buffer), event);
    return named;
}

//! The Browser's fetch observer (fetch.network.observer): the one slot of
//! the Browser's window thread on its network context, set once to the
//! Browser's own dispatcher, as the navigation observer's slot is
//! (Browser.notifyMilestone; GitHub #529).
//!
//! The dispatcher tells the Browser's network idleness each fetch's start
//! and end (network_idleness.zig: a document's fetches in flight - Blink's
//! ResourceLoadObserverForFrame, which every frame's fetcher has, DevTools
//! or not), says which go past the cache for a reload that ignores it
//! (cache_reload.zig), then passes every call on, unchanged, to the Browser's
//! fetch listener if it has one (`Browser.setFetchListener`): DevTools'
//! Network events and Fetch interception (devtools/fetch_observer.zig), which
//! owned the slot itself before. A hook the listener does not have is not set
//! here either, so fetch asks nothing it did not ask before - nobody
//! listening costs the four calls that the Browser itself needs.
//!
//! On the Browser's window thread (NetworkContext.observerHere: a worker's
//! fetch, on its own thread, never reaches the slot).

const fetch = @import("fetch");
const network = fetch.network;
const Observer = network.observer.Observer;
const InternalRequest = fetch.internal.InternalRequest;
const InternalResponse = fetch.internal.InternalResponse;
const CacheBypass = network.observer.CacheBypass;
const NetworkIdleness = @import("network_idleness.zig").NetworkIdleness;
const CacheReloads = @import("cache_reload.zig").CacheReloads;

pub const FetchDispatch = struct {
    /// The Browser's network idleness, which hears every fetch's start and
    /// end. BORROWED: the Browser's, which outlives the slot.
    idleness: *NetworkIdleness,
    /// The Browser's reloads past the cache. BORROWED, as the idleness.
    cache_reloads: *CacheReloads,
    /// What every call is passed on to: DevTools' fetch observer, or null.
    listener: ?Observer = null,

    /// The Observer the Browser's slot holds: the count's three calls, the
    /// cache's, and each call its listener has.
    pub fn observer(self: *FetchDispatch) Observer {
        var o: Observer = .{
            .context = self,
            .will_send_request = willSendRequest,
            .loading_finished = loadingFinished,
            .loading_failed = loadingFailed,
            .bypass_cache = bypassCache,
        };
        const l = self.listener orelse return o;
        if (l.redirect_received != null) o.redirect_received = redirectReceived;
        if (l.bypass_service_worker != null) o.bypass_service_worker = bypassServiceWorker;
        if (l.refuses_request != null) o.refuses_request = refusesRequest;
        if (l.served_from_cache != null) o.served_from_cache = servedFromCache;
        if (l.request_sent != null) o.request_sent = requestSent;
        if (l.response_head_received != null) o.response_head_received = responseHeadReceived;
        if (l.response_received != null) o.response_received = responseReceived;
        if (l.data_received != null) o.data_received = dataReceived;
        if (l.event_source_message != null) o.event_source_message = eventSourceMessage;
        if (l.intercept_request != null) o.intercept_request = interceptRequest;
        if (l.intercept_response != null) o.intercept_response = interceptResponse;
        if (l.intercept_auth != null) o.intercept_auth = interceptAuth;
        if (l.interception_dropped != null) o.interception_dropped = interceptionDropped;
        return o;
    }

    /// The listener of the dispatcher this thread's slot of `context` holds:
    /// for a task of the Browser's thread that finds its DevTools again from
    /// the network context a request carried (a worker's Network event on
    /// its way to its page, devtools/worker_fetch_observer.zig). Null when
    /// the slot is no Browser's dispatcher or it has no listener.
    pub fn listenerHere(context: *const network.NetworkContext) ?*const Observer {
        const o = context.observerHere() orelse return null;
        const will_send = o.will_send_request orelse return null;
        if (will_send != &willSendRequest) return null;
        const self: *FetchDispatch = @ptrCast(@alignCast(o.context));
        return if (self.listener) |*l| l else null;
    }

    fn of(context: *anyopaque) *FetchDispatch {
        return @ptrCast(@alignCast(context));
    }

    // A CORS preflight is no request of the document's: the one that it is for
    // is counted (Blink's fetcher never hears of it).

    fn willSendRequest(context: *anyopaque, request: *const InternalRequest) u64 {
        const self = of(context);
        if (request.preflight_of == null) self.idleness.requestStarted(request);
        const l = self.listener orelse return 0;
        const call = l.will_send_request orelse return 0;
        return call(l.context, request);
    }

    fn loadingFinished(context: *anyopaque, request: *const InternalRequest, encoded_length: u64) void {
        const self = of(context);
        if (self.listener) |l| if (l.loading_finished) |call| call(l.context, request, encoded_length);
        if (request.preflight_of == null) self.idleness.requestEnded(request);
    }

    fn loadingFailed(context: *anyopaque, request: *const InternalRequest, error_text: []const u8, canceled: bool) void {
        const self = of(context);
        if (self.listener) |l| if (l.loading_failed) |call| call(l.context, request, error_text, canceled);
        if (request.preflight_of == null) self.idleness.requestEnded(request);
    }

    // Passed on as they are, but for the cache's.

    fn redirectReceived(context: *anyopaque, request: *const InternalRequest, response: *const InternalResponse) void {
        const l = of(context).listener orelse return;
        const call = l.redirect_received orelse return;
        call(l.context, request, response);
    }

    fn bypassCache(context: *anyopaque, request: *const InternalRequest) CacheBypass {
        const self = of(context);
        if (self.cache_reloads.coversRequest(request)) return .reload;
        const l = self.listener orelse return .none;
        const call = l.bypass_cache orelse return .none;
        return call(l.context, request);
    }

    fn bypassServiceWorker(context: *anyopaque, request: *const InternalRequest) bool {
        const l = of(context).listener orelse return false;
        const call = l.bypass_service_worker orelse return false;
        return call(l.context, request);
    }

    fn refusesRequest(context: *anyopaque, request: *const InternalRequest) bool {
        const l = of(context).listener orelse return false;
        const call = l.refuses_request orelse return false;
        return call(l.context, request);
    }

    fn servedFromCache(context: *anyopaque, request: *const InternalRequest) void {
        const l = of(context).listener orelse return;
        const call = l.served_from_cache orelse return;
        call(l.context, request);
    }

    fn requestSent(context: *anyopaque, request: *const InternalRequest, network_request: *const network.NetworkRequest) void {
        const l = of(context).listener orelse return;
        const call = l.request_sent orelse return;
        call(l.context, request, network_request);
    }

    fn responseHeadReceived(context: *anyopaque, request: *const InternalRequest, network_response: *const network.NetworkResponse) void {
        const l = of(context).listener orelse return;
        const call = l.response_head_received orelse return;
        call(l.context, request, network_response);
    }

    fn responseReceived(context: *anyopaque, request: *const InternalRequest, response: *const InternalResponse) void {
        const l = of(context).listener orelse return;
        const call = l.response_received orelse return;
        call(l.context, request, response);
    }

    fn dataReceived(context: *anyopaque, request: *const InternalRequest, bytes: []const u8) void {
        const l = of(context).listener orelse return;
        const call = l.data_received orelse return;
        call(l.context, request, bytes);
    }

    fn eventSourceMessage(context: *anyopaque, request: *const InternalRequest, message: *const network.observer.EventSourceMessage) void {
        const l = of(context).listener orelse return;
        const call = l.event_source_message orelse return;
        call(l.context, request, message);
    }

    fn interceptRequest(context: *anyopaque, request: *const InternalRequest, network_request: *const network.NetworkRequest, interception: network.observer.Interception) bool {
        const l = of(context).listener orelse return false;
        const call = l.intercept_request orelse return false;
        return call(l.context, request, network_request, interception);
    }

    fn interceptResponse(context: *anyopaque, request: *const InternalRequest, network_request: *const network.NetworkRequest, answer: network.observer.NetworkAnswer, interception: network.observer.Interception) bool {
        const l = of(context).listener orelse return false;
        const call = l.intercept_response orelse return false;
        return call(l.context, request, network_request, answer, interception);
    }

    fn interceptAuth(context: *anyopaque, request: *const InternalRequest, challenge: *const network.observer.AuthChallenge, interception: network.observer.Interception) bool {
        const l = of(context).listener orelse return false;
        const call = l.intercept_auth orelse return false;
        return call(l.context, request, challenge, interception);
    }

    fn interceptionDropped(context: *anyopaque, request_id: u64) void {
        const l = of(context).listener orelse return;
        const call = l.interception_dropped orelse return;
        call(l.context, request_id);
    }
};

test "every hook that a listener has is passed on" {
    const testing = @import("std").testing;
    const hooks = @typeInfo(Observer).@"struct";
    var dispatch: FetchDispatch = .{ .idleness = undefined, .cache_reloads = undefined, .listener = .{ .context = undefined } };
    inline for (hooks.field_names, hooks.field_types) |name, T| {
        if (comptime @typeInfo(T) == .optional) @field(dispatch.listener.?, name) = @ptrCast(&FetchDispatch.observer);
    }
    const passed = dispatch.observer();
    inline for (hooks.field_names, hooks.field_types) |name, T| {
        // Else a listener's hook is one that nobody calls, and nothing says so.
        errdefer @import("std").debug.print("a listener's {s} is not passed on\n", .{name});
        if (comptime @typeInfo(T) == .optional) try testing.expect(@field(passed, name) != null);
    }
}

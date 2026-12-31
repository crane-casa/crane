//! The Network domain on worker sessions (CDP worker targets, GH #87, batch
//! F3b), on the worker's thread - and the neighbour Puppeteer's and the
//! probes' clients send a worker session: Emulation (its user agent). Fetch
//! on a shared or service worker's session is the devtools thread's
//! (domains/fetch.zig WorkerHandlers, batch F3c2a). What a worker target's
//! session sets reaches that worker's own requests. Chrome: each worker target is its
//! own override and throttling client - rules sent to a dedicated worker's
//! session block its fetch, the page session's do not (lane mcp4's probe,
//! tmp/probes/mcp4-workers/result-3.txt) - and one NetworkHandler serves
//! every target type (content/browser/devtools/protocol/network_handler.cc),
//! so the checks and answers are the page's (network_rules.zig). Lane
//! cdpworker1's probes (Chrome for Testing 157.0.8103.78,
//! tmp/probes/cdpworker1/result-chrome-1.txt, result-chrome-3.txt):
//! - extra headers apply only while Network is enabled, and Network.disable
//!   clears them and the rules (as on a page: lane mcp4's F1 follow-up). The
//!   rules of emulateNetworkConditionsByRule hold in Crane from the command
//!   on (network.zig `State.rules`, GitHub #1534);
//! - Network.setUserAgentOverride and Emulation.setUserAgentOverride change
//!   the worker's requests' User-Agent, not its navigator.userAgent, and its
//!   languages, for its requests and its navigator (Chrome 160, GitHub #1306);
//! - Emulation.setDeviceMetricsOverride is "Operation is only supported for
//!   pages, not workers".
//!
//! The overrides are the worker's own record (its WorkerHost's
//! devtools_overrides, html.worker_inspection.Overrides), one for all of its
//! sessions: each session's rules and headers are held beside the others'
//! (GitHub #1780), of the other groups the last setter wins, and a session's
//! detach clears only what it set.

const std = @import("std");
const Allocator = std.mem.Allocator;
const protocol = @import("../protocol/root.zig");
const rules_mod = @import("network_rules.zig");
const network_resources = @import("../network_resources.zig");
const body_text = @import("../body_text.zig");
const worker_fetch_observer = @import("../worker_fetch_observer.zig");
const WorkerSession = @import("../worker_session.zig").WorkerSession;
const host_overrides = @import("html").window.host_overrides;

const N = protocol.Network;

/// Per-session state of the domain, on the worker's thread.
pub const State = struct {
    enabled: bool = false,
    /// Network.setCacheDisabled (the worker's requests read it with F3c's
    /// observer).
    cache_disabled: bool = false,
    /// Network.setBypassServiceWorker, in force while Network is enabled.
    bypass_service_worker: bool = false,
    /// Network.setBlockedURLs: the worker's requests that are refused while
    /// Network is enabled (worker_fetch_observer.zig refusesRequest). OWNED
    /// (session.allocator).
    blocked: rules_mod.BlockedUrls = .{},
    /// setExtraHTTPHeaders' set, kept while Network is disabled too. OWNED
    /// (session.allocator).
    extra_headers: []host_overrides.ExtraHeader = &.{},
    /// The rules of emulateNetworkConditionsByRule, which hold from the
    /// command on, or the one of emulateNetworkConditions, which holds while
    /// Network is enabled (network.zig `State.rules`); only the record's
    /// network rules are used, as nobody's. OWNED (session.allocator).
    rules: host_overrides.HostOverrides = .{},
    /// The bodies and post data of the worker's requests, kept for
    /// getResponseBody / getRequestPostData (network_resources.zig, as a page
    /// session's), from Network.enable on. OWNED.
    resources: ?network_resources.NetworkResources = null,
    /// How long a request's body may be for requestWillBeSent to have it
    /// (network_resources.mostPostData), from Network.enable on.
    max_post_data_size: u64 = 0,
    /// It heard that a service worker's own script was asked for: Network was enabled by then.
    heard_script: bool = false,
};

fn owner(session: *WorkerSession) host_overrides.Owner {
    return @intFromPtr(session);
}

/// What the session set onto the worker's record (rules, headers), from its
/// kept state.
fn apply(session: *WorkerSession) Allocator.Error!void {
    const overrides = session.relay.overrides orelse return;
    try overrides.record.setExtraHeaders(overrides.allocator, owner(session), session.network.extra_headers);
    try applyRules(session);
}

fn applyRules(session: *WorkerSession) Allocator.Error!void {
    const overrides = session.relay.overrides orelse return;
    try overrides.record.setNetworkConditions(overrides.allocator, owner(session), session.network.rules.network_rules.items);
}

/// The rules and headers the session put on the worker's record, off it.
fn unapply(session: *WorkerSession) void {
    const overrides = session.relay.overrides orelse return;
    overrides.record.dropExtraHeaders(overrides.allocator, owner(session));
    dropRules(session);
}

fn dropRules(session: *WorkerSession) void {
    const overrides = session.relay.overrides orelse return;
    overrides.record.dropNetworkConditions(overrides.allocator, owner(session));
}

/// Network.disable's (and the detach's): rules and headers go.
fn clear(session: *WorkerSession) void {
    unapply(session);
    const state = &session.network;
    rules_mod.freeHeaders(session.allocator, state.extra_headers);
    state.extra_headers = &.{};
    state.rules.freeNetworkConditions(session.allocator);
    state.blocked.deinit(session.allocator);
    state.enabled = false;
    state.cache_disabled = false;
}

/// The session's detach (WorkerSession.detachOnWorker): what it set goes,
/// its user agent override too.
pub fn sessionEnded(session: *WorkerSession) void {
    clear(session);
    if (session.network.resources) |*r| r.deinit();
    session.network.resources = null;
    const overrides = session.relay.overrides orelse return;
    const was_off_line = overrides.record.network_state_offline;
    overrides.record.clearOwnedBy(overrides.allocator, owner(session));
    if (overrides.record.network_state_offline != was_off_line) networkChanged(session);
}

/// The worker's script hears of its network in a task of its own
/// (html.worker_host `takeNetworkState`).
fn networkChanged(session: *WorkerSession) void {
    if (session.relay.link) |link| link.networkChanged();
}

/// Whether the worker is off line, as its own session says: its
/// navigator.onLine, and no page's. A page's session says it for the page and
/// for its workers (html.emulated_network); a service worker, which is of no
/// page, has it from here.
fn setOffLine(session: *WorkerSession, off_line: bool) !void {
    const overrides = session.relay.overrides orelse return session.fail("Not supported");
    if (overrides.record.setNetworkStateOffline(owner(session), off_line)) networkChanged(session);
}

/// Blink's InspectorNetworkAgent::overrideNetworkState, which every agent of a
/// worker has.
pub fn overrideNetworkState(session: *WorkerSession, params: N.overrideNetworkState.Params) !N.overrideNetworkState.Result {
    try setOffLine(session, params.offline);
    return .{};
}

/// As a page session's (domains/network.zig, Blink's
/// InspectorNetworkAgent::enable): the buffer limits and the post data
/// limit, then the domain on.
pub fn enable(session: *WorkerSession, params: N.enable.Params) !N.enable.Result {
    const state = &session.network;
    const total: u64 = if (params.maxTotalBufferSize) |v| std.math.lossyCast(u64, v) else network_resources.default_total_buffer_size;
    const one: u64 = if (params.maxResourceBufferSize) |v| std.math.lossyCast(u64, v) else network_resources.default_resource_buffer_size;
    if (state.resources == null) state.resources = network_resources.NetworkResources.init(session.allocator);
    state.resources.?.setLimits(total, one);
    state.max_post_data_size = network_resources.mostPostData(params.maxPostDataSize, one);
    session.network.enabled = true;
    session.link.hearNetwork(true);
    // Headers and rules set while disabled apply from now on.
    try apply(session);
    return .{};
}

/// Chrome's NetworkHandler::Disable: its extra headers and conditions
/// cleared.
pub fn disable(session: *WorkerSession, _: N.disable.Params) !N.disable.Result {
    clear(session);
    session.link.hearNetwork(false);
    return .{};
}

/// A worker request's body, as a page session answers its own
/// (domains/network.zig getResponseBody; result-chrome-4.txt: the worker's
/// session answers it).
pub fn getResponseBody(session: *WorkerSession, params: N.getResponseBody.Params) !N.getResponseBody.Result {
    const resources = if (session.network.resources) |*r| r else return session.fail("No resource with given identifier found");
    const id = worker_fetch_observer.parseRequestId(session.relay, params.requestId) orelse return session.fail("No resource with given identifier found");
    switch (resources.body(id)) {
        .unknown => return session.fail("No resource with given identifier found"),
        .evicted => return session.fail("Request content was evicted from inspector cache"),
        .none => return session.fail("No data found for resource with given identifier"),
        .content => |c| {
            const reported = try body_text.told(session.arena.?, c.bytes, c.resource.textSource());
            return .{ .body = reported.text, .base64Encoded = reported.base64 };
        },
    }
}

/// A worker request's body as it comes (domains/network.zig streamResourceContent).
pub fn streamResourceContent(session: *WorkerSession, params: N.streamResourceContent.Params) !N.streamResourceContent.Result {
    const not_known = network_resources.NetworkResources.not_known;
    const resources = if (session.network.resources) |*r| r else return session.fail(not_known);
    return switch (resources.stream(worker_fetch_observer.parseRequestId(session.relay, params.requestId) orelse return session.fail(not_known))) {
        .refused => |why| session.fail(why),
        .came => |bytes| .{ .bufferedData = try body_text.base64(session.arena.?, bytes) },
    };
}

/// A worker request's post data (domains/network.zig getRequestPostData).
pub fn getRequestPostData(session: *WorkerSession, params: N.getRequestPostData.Params) !N.getRequestPostData.Result {
    const resources = if (session.network.resources) |*r| r else return session.fail("No resource with given id was found");
    const id = worker_fetch_observer.parseRequestId(session.relay, params.requestId) orelse return session.fail("No resource with given id was found");
    var known = false;
    const data = resources.postData(id, &known);
    if (!known) return session.fail("No resource with given id was found");
    const bytes = data orelse return session.fail("No post data available for the request");
    const reported = try network_resources.reportedPostData(session.arena.?, bytes);
    return .{ .postData = reported.text, .base64Encoded = reported.base64 };
}

pub fn setCacheDisabled(session: *WorkerSession, params: N.setCacheDisabled.Params) !N.setCacheDisabled.Result {
    session.network.cache_disabled = params.cacheDisabled;
    return .{};
}

/// The worker's own requests go past its service worker.
pub fn setBypassServiceWorker(session: *WorkerSession, params: N.setBypassServiceWorker.Params) !N.setBypassServiceWorker.Result {
    session.network.bypass_service_worker = params.bypass;
    return .{};
}

/// As on a page session (network.zig): the list of the worker's own requests
/// - a page's session's list reaches none of them, as in Chrome 160.
pub fn setBlockedURLs(session: *WorkerSession, params: N.setBlockedURLs.Params) !N.setBlockedURLs.Result {
    switch (try rules_mod.BlockedUrls.read(session.allocator, params)) {
        .bad_pattern => |p| return session.failWithCode(.invalid_params, try rules_mod.badPattern(session.arena.?, p)),
        .list => |list| {
            session.network.blocked.deinit(session.allocator);
            session.network.blocked = list;
        },
    }
    return .{};
}

pub fn canEmulateNetworkConditions(_: *WorkerSession, _: N.canEmulateNetworkConditions.Params) !N.canEmulateNetworkConditions.Result {
    return .{ .result = true };
}

/// The worker's requests send `userAgent`; its navigator keeps the copy it
/// was made with (result-chrome-1.txt). `acceptLanguage` is what both say from
/// here on (NavigatorLanguage.zig, user_agent_override.zig): a client sends it to
/// each worker of a page that has a locale, before the worker's script runs.
pub fn setUserAgentOverride(session: *WorkerSession, params: N.setUserAgentOverride.Params) !N.setUserAgentOverride.Result {
    try setUserAgent(session, params.userAgent, params.platform, params.acceptLanguage);
    return .{};
}

fn setUserAgent(session: *WorkerSession, user_agent: []const u8, platform: ?[]const u8, accept_language: ?[]const u8) !void {
    const overrides = session.relay.overrides orelse return session.fail("Not supported");
    // As a page session's (emulation.zig): each field applies only when
    // non-empty; all empty clears this session's override.
    const no_platform = if (platform) |given| given.len == 0 else true;
    const no_language = if (accept_language) |given| given.len == 0 else true;
    if (user_agent.len == 0 and no_platform and no_language) {
        if (overrides.record.user_agent_owner == owner(session)) try overrides.record.setUserAgent(overrides.allocator, 0, null, null, null);
        return;
    }
    try overrides.record.setUserAgent(overrides.allocator, owner(session), user_agent, platform, accept_language);
}

/// As on a page session (network.zig): the rules the worker's own requests
/// follow from now on.
pub fn emulateNetworkConditionsByRule(session: *WorkerSession, params: N.emulateNetworkConditionsByRule.Params) !N.emulateNetworkConditionsByRule.Result {
    if (session.relay.overrides == null) return session.fail("Not supported");
    const arena = session.arena.?;
    const compiled = try rules_mod.compileRules(session.allocator, params);
    const rules = switch (compiled) {
        .rules => |r| r,
        .bad_pattern => |p| return session.failWithCode(.invalid_params, try rules_mod.badPattern(arena, p)),
    };
    // The kept record copies them.
    defer rules_mod.freeRules(session.allocator, rules);
    try session.network.rules.setNetworkConditions(session.allocator, 0, rules);
    try applyRules(session);
    return .{ .ruleIds = try rules_mod.ruleIds(arena, params.matchedNetworkConditions.len) };
}

/// Chrome's deprecated Network.emulateNetworkConditions: overrideNetworkState,
/// and its one rule for every request of the worker, the by-rule way.
pub fn emulateNetworkConditions(session: *WorkerSession, params: N.emulateNetworkConditions.Params) !N.emulateNetworkConditions.Result {
    if (session.relay.overrides == null) return session.fail("Not supported");
    if (params.latency < 0) return session.failWithCode(.invalid_params, "Latency cannot be negative");
    const conditions = rules_mod.conditionsOf(params);
    const state = &session.network;
    if (conditions.isDefault()) {
        state.rules.freeNetworkConditions(session.allocator);
    } else {
        const one = [_]host_overrides.NetworkRule{.{ .url_pattern = "", .conditions = conditions }};
        try state.rules.setNetworkConditions(session.allocator, 0, &one);
    }
    if (state.enabled) try applyRules(session) else dropRules(session);
    try setOffLine(session, params.offline);
    return .{};
}

/// Chrome's NetworkHandler::SetExtraHTTPHeaders: the worker's requests carry
/// them while Network is enabled.
pub fn setExtraHTTPHeaders(session: *WorkerSession, params: N.setExtraHTTPHeaders.Params) !N.setExtraHTTPHeaders.Result {
    if (session.relay.overrides == null) return session.fail("Not supported");
    const parsed = try rules_mod.parseHeaders(session.allocator, params.headers);
    const headers = switch (parsed) {
        .headers => |h| h,
        .refused => |message| return session.failWithCode(.invalid_params, message),
    };
    const state = &session.network;
    rules_mod.freeHeaders(session.allocator, state.extra_headers);
    state.extra_headers = headers;
    if (state.enabled) try apply(session);
    return .{};
}

/// Emulation on a worker session: its user agent reaches its requests
/// (result-chrome-3.txt); the page-only commands refuse.
pub const Emulation = struct {
    const E = protocol.Emulation;

    pub fn setUserAgentOverride(session: *WorkerSession, params: E.setUserAgentOverride.Params) !E.setUserAgentOverride.Result {
        try setUserAgent(session, params.userAgent, params.platform, params.acceptLanguage);
        return .{};
    }

    /// result-chrome-1.txt: -32000 on a dedicated worker's session.
    pub fn setDeviceMetricsOverride(session: *WorkerSession, _: E.setDeviceMetricsOverride.Params) !E.setDeviceMetricsOverride.Result {
        return session.fail("Operation is only supported for pages, not workers");
    }
};

//! The Network domain on page sessions (tmp/plans/cdp-part1-design.md 3.9):
//! the session's switches and its kept bodies. The events come from the
//! Browser's fetch observer (src/devtools/fetch_observer.zig), which reports a
//! request to every session of its tab with Network enabled - Blink's
//! InspectorNetworkAgent, enabled per session (third_party/blink/renderer/
//! core/inspector/inspector_network_agent.cc) - and keeps each request's
//! bodies in the session's NetworkResources (network_resources.zig: Blink's
//! NetworkResourcesData) for getResponseBody and getRequestPostData.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const dom = @import("dom");
const fetch = @import("fetch");
const interfaces = @import("interfaces");
const PageSession = @import("../page_session.zig").PageSession;
const protocol = @import("../protocol/root.zig");
const params_reader = @import("../params.zig");
const network_resources = @import("../network_resources.zig");
const body_text = @import("../body_text.zig");
const fetch_observer = @import("../fetch_observer.zig");
const frames = @import("../frames.zig");
const rules_mod = @import("network_rules.zig");
const network_resource = @import("network_resource.zig");

const N = protocol.Network;
const log = std.log.scoped(.devtools);
const NetworkResources = network_resources.NetworkResources;

/// Per-session state of the domain.
pub const State = struct {
    enabled: bool = false,
    /// Network.setCacheDisabled: the tab's requests go past the HTTP cache.
    cache_disabled: bool = false,
    /// Network.setBypassServiceWorker: the tab's requests go past its service
    /// workers while Network is enabled (fetch_observer.zig
    /// bypassServiceWorker); kept while it is disabled, as Chrome keeps it.
    bypass_service_worker: bool = false,
    /// Network.setBlockedURLs: the requests of the tab's documents that are
    /// refused, kept while Network is disabled too and in force while it is
    /// enabled (fetch_observer.zig refusesRequest). OWNED (session.allocator).
    blocked: rules_mod.BlockedUrls = .{},
    /// How long a request's body may be for requestWillBeSent to have it
    /// (network_resources.mostPostData), from Network.enable on.
    max_post_data_size: u64 = 0,
    /// The kept bodies, while Network is enabled; null before.
    resources: ?NetworkResources = null,
    /// Network.setExtraHTTPHeaders' set (Chrome's NetworkHandler
    /// extra_headers_), kept while Network is disabled too: the tab's
    /// requests carry it only while Network is enabled (`applyHeaders`).
    /// OWNED (session.allocator).
    extra_headers: []host_overrides.ExtraHeader = &.{},
    /// The session's rules. Those of emulateNetworkConditionsByRule hold from
    /// the command on ([ruling cmds1-28], GitHub #1534): a client that keeps
    /// its pages away from an address tells a popup so before it lets it go,
    /// and Puppeteer enables this domain only for a page that somebody works
    /// with. In Chrome 160 they hold for navigations from then on, and for
    /// what the page itself asks for only while the domain is enabled. The one
    /// rule of emulateNetworkConditions, the page's connection, holds while it
    /// is (Chrome 157: raw-CDP probe, lane mcp4 F1-follow-up,
    /// tmp/probes/mcp4-workers/result-3.txt). Network.disable clears either,
    /// as in Chrome (NetworkHandler::Disable's SetNetworkConditions({},
    /// false)). Only the record's network rules are used, as nobody's: it is
    /// the session's alone, and goes to another object of it at a crash. OWNED
    /// (session.allocator).
    rules: host_overrides.HostOverrides = .{},
    /// Whether they are emulateNetworkConditionsByRule's.
    by_rule: bool = false,
    /// What the client loads through a frame (network_resource.zig), each OWNED, and the
    /// list (session.allocator). They end with the session, not with the domain.
    loads: std.ArrayListUnmanaged(*network_resource.Load) = .empty,
};

fn clear(session: *PageSession) void {
    const state = &session.states.Network;
    if (state.resources) |*r| r.deinit();
    dropHeaders(session);
    dropNetworkEmulation(session);
    freeHeaders(session);
    state.rules.freeNetworkConditions(session.allocator);
    state.blocked.deinit(session.allocator);
    state.* = .{ .bypass_service_worker = state.bypass_service_worker, .loads = state.loads };
}

/// Whether the session's tab is off line from here, as the session says
/// (html.emulated_network): its windows hear of a change, and its workers.
fn setOffLine(session: *PageSession, bc: *frames.BrowsingContext, owner: host_overrides.Owner, off_line: bool) bool {
    const browser = session.browser orelse return bc.host_overrides.setNetworkStateOffline(owner, off_line);
    return emulated_network.setOffLine(browser.scope, bc, owner, off_line);
}

/// Clear this session's network emulation overrides on its tab, firing a
/// trusted `online` event if navigator.onLine transitioned back to online.
/// At the session's end too, before its other overrides go (emulation.zig
/// `sessionEnded`), which tell nobody.
pub fn dropNetworkEmulation(session: *PageSession) void {
    dropRules(session);
    const bc = frames.navigable(session, session.tab) orelse return;
    const owner: host_overrides.Owner = @intFromPtr(session);
    if (bc.host_overrides.network_state_owner == owner) {
        if (setOffLine(session, bc, 0, false)) {
            fireOnlineOfflineEvent(session, bc, "online");
        }
    }
}

/// The session's rules off its tab.
fn dropRules(session: *PageSession) void {
    holdTheRestTo(session, &.{}) catch {};
    const bc = frames.navigable(session, session.tab) orelse return;
    bc.host_overrides.dropNetworkConditions(bc.allocator, @intFromPtr(session));
}

/// The session's extra headers onto its tab, which every request of its
/// documents then carries: Chrome applies a session's headers only while
/// its Network domain is enabled (devtools_instrumentation.cc
/// ApplyNetworkRequestOverrides skips a NetworkHandler that is not
/// enabled; Blink's InspectorNetworkAgent::PrepareRequest is reached only
/// through an enabled agent).
fn applyHeaders(session: *PageSession) !void {
    const bc = frames.navigable(session, session.tab) orelse return;
    try bc.host_overrides.setExtraHeaders(bc.allocator, @intFromPtr(session), session.states.Network.extra_headers);
}

/// The session's rules onto its tab, beside those of its other sessions (or,
/// with none, the session's rules off it).
fn applyRules(session: *PageSession) !void {
    const bc = frames.navigable(session, session.tab) orelse return;
    const rules = session.states.Network.rules.network_rules.items;
    try bc.host_overrides.setNetworkConditions(bc.allocator, @intFromPtr(session), rules);
    try holdTheRestTo(session, if (rules_mod.nameAddresses(rules)) rules else &.{});
}

/// The rules that keep its page away from an address onto the requests of its
/// browser context that are no page's (rules_in_force.zig). With none it
/// cannot fail.
fn holdTheRestTo(session: *PageSession, rules: []const host_overrides.NetworkRule) !void {
    const browser = session.browser orelse return;
    const network = try browser.scope.of(fetch.network.NetworkContext);
    try network.rules_in_force.set(network.allocator, @intFromPtr(session), rules);
}

/// A page's session in the browser's process, whose page has a process of its own: what `command` says of the addresses that the page is kept
/// away from holds for the requests of its browser context that are no page's too (`holdTheRestTo`), and those go out from this process or from
/// another one than the page's: `network` has the rules of all its sessions. (GitHub #691.)
pub fn holdTheBrowserTo(network: *fetch.network.NetworkContext, session: usize, allocator: std.mem.Allocator, command: *const json_rpc.Command) void {
    if (std.mem.eql(u8, command.method, N.emulateNetworkConditionsByRule.method)) {
        const params = params_reader.read(N.emulateNetworkConditionsByRule.Params, allocator, command.params) catch return;
        // (A pattern that is none is an error of the command, which changes nothing.)
        const rules = switch (rules_mod.compileRules(allocator, params) catch return) {
            .rules => |rules| rules,
            .bad_pattern => return,
        };
        defer rules_mod.freeRules(allocator, rules);
        network.rules_in_force.set(network.allocator, session, if (rules_mod.nameAddresses(rules)) rules else &.{}) catch return;
    } else if (std.mem.eql(u8, command.method, N.emulateNetworkConditions.method)) {
        const params = params_reader.read(N.emulateNetworkConditions.Params, allocator, command.params) catch return;
        if (params.latency >= 0) letTheBrowserGo(network, session);
    } else if (std.mem.eql(u8, command.method, N.disable.method)) letTheBrowserGo(network, session);
}

/// `holdTheBrowserTo`'s are over.
pub fn letTheBrowserGo(network: *fetch.network.NetworkContext, session: usize) void {
    // (With none it cannot fail.)
    network.rules_in_force.set(network.allocator, session, &.{}) catch {};
}

/// The session's extra headers off its tab.
fn dropHeaders(session: *PageSession) void {
    const bc = frames.navigable(session, session.tab) orelse return;
    bc.host_overrides.dropExtraHeaders(bc.allocator, @intFromPtr(session));
}

fn freeHeaders(session: *PageSession) void {
    const state = &session.states.Network;
    for (state.extra_headers) |header| {
        session.allocator.free(header.name);
        session.allocator.free(header.value);
    }
    if (state.extra_headers.len > 0) session.allocator.free(state.extra_headers);
    state.extra_headers = &.{};
}

/// Blink's InspectorNetworkAgent::enable: the buffer limits (defaults
/// kDefaultTotalBufferSize / kDefaultResourceBufferSize) and the post data
/// limit, then the agent on.
pub fn enable(session: *PageSession, params: N.enable.Params) !N.enable.Result {
    const state = &session.states.Network;
    const total: u64 = if (params.maxTotalBufferSize) |v| std.math.lossyCast(u64, v) else network_resources.default_total_buffer_size;
    const one: u64 = if (params.maxResourceBufferSize) |v| std.math.lossyCast(u64, v) else network_resources.default_resource_buffer_size;
    if (state.resources == null) state.resources = NetworkResources.init(session.allocator);
    state.resources.?.setLimits(total, one);
    state.max_post_data_size = network_resources.mostPostData(params.maxPostDataSize, one);
    state.enabled = true;
    session.link.hearNetwork(true);
    // Headers and rules set while disabled apply from now on.
    if (state.extra_headers.len > 0) try applyHeaders(session);
    if (state.rules.network_rules.items.len > 0) try applyRules(session);
    return .{};
}

/// Chrome's NetworkHandler::Disable: the agent off and its extra headers
/// cleared (`extra_headers_.clear()`).
pub fn disable(session: *PageSession, _: N.disable.Params) !N.disable.Result {
    clear(session);
    session.link.hearNetwork(false);
    return .{};
}

pub fn sessionEnded(session: *PageSession) void {
    clear(session);
    network_resource.endAll(session);
}

pub fn setCacheDisabled(session: *PageSession, params: N.setCacheDisabled.Params) !N.setCacheDisabled.Result {
    session.states.Network.cache_disabled = params.cacheDisabled;
    return .{};
}

/// The tab's requests go to the network, not to a service worker: Playwright's
/// `serviceWorkers: 'block'` and Puppeteer's `setBypassServiceWorker()` (GitHub #1001).
/// A page that is loaded meanwhile has no controller; a service worker can still be
/// registered, and runs.
///
/// One that claims its clients then (Clients' claim(), Service Workers 4.3.4) has the page
/// too, which hears `controllerchange`; the page's requests go past it all the same. Chrome
/// 160 has no client for a page that it loaded so, and claims none: by the standard a page
/// is one whoever answers its requests, and the one that waits for its controller goes on.
pub fn setBypassServiceWorker(session: *PageSession, params: N.setBypassServiceWorker.Params) !N.setBypassServiceWorker.Result {
    session.states.Network.bypass_service_worker = params.bypass;
    return .{};
}

pub const loadNetworkResource = network_resource.loadNetworkResource;

/// Blink's InspectorNetworkAgent::setBlockedURLs (network_rules.zig
/// BlockedUrls): the session's list replaced - emptied when neither is given
/// - or, for a pattern that is no URLPattern, kept as it was. Network.disable
/// forgets it whole; Chrome 160 keeps the compiled patterns there, because
/// its disable() clears only the state it would restore them from.
pub fn setBlockedURLs(session: *PageSession, params: N.setBlockedURLs.Params) !N.setBlockedURLs.Result {
    switch (try rules_mod.BlockedUrls.read(session.allocator, params)) {
        .bad_pattern => |p| return session.failWithCode(.invalid_params, try rules_mod.badPattern(session.arena.?, p)),
        .list => |list| {
            const state = &session.states.Network;
            state.blocked.deinit(session.allocator);
            state.blocked = list;
        },
    }
    return .{};
}

/// A main-frame commit of the session's tab: every kept record goes but
/// the committing navigation's (InspectorNetworkAgent::DidCommitLoad ->
/// NetworkResourcesData::Clear(loader id)).
pub fn onNavigation(session: *PageSession, milestone: *const frames.Milestone) void {
    if (milestone.navigable_id != session.tab) return;
    switch (milestone.event) {
        .committed => if (session.states.Network.resources) |*r| r.clearExcept(milestone.navigation_id),
        else => {},
    }
}

/// Blink's InspectorNetworkAgent::GetResponseBody, its messages.
pub fn getResponseBody(session: *PageSession, params: N.getResponseBody.Params) !N.getResponseBody.Result {
    const resources = if (session.states.Network.resources) |*r| r else return session.fail("No resource with given identifier found");
    const id = fetch_observer.parseRequestId(session, params.requestId) orelse return session.fail("No resource with given identifier found");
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

/// What has come of a response, and from now on `data` in each of its Network.dataReceived events: a body read as it comes
/// (GitHub #1558). For a request that is under way.
pub fn streamResourceContent(session: *PageSession, params: N.streamResourceContent.Params) !N.streamResourceContent.Result {
    const not_known = network_resources.NetworkResources.not_known;
    const resources = if (session.states.Network.resources) |*r| r else return session.fail(not_known);
    return switch (resources.stream(fetch_observer.parseRequestId(session, params.requestId) orelse return session.fail(not_known))) {
        .refused => |why| session.fail(why),
        .came => |bytes| .{ .bufferedData = try body_text.base64(session.arena.?, bytes) },
    };
}

/// Blink's InspectorNetworkAgent::getRequestPostData, its messages: the
/// body as sent, UTF-8 text or base64.
pub fn getRequestPostData(session: *PageSession, params: N.getRequestPostData.Params) !N.getRequestPostData.Result {
    const resources = if (session.states.Network.resources) |*r| r else return session.fail("No resource with given id was found");
    const id = fetch_observer.parseRequestId(session, params.requestId) orelse return session.fail("No resource with given id was found");
    var known = false;
    const data = resources.postData(id, &known);
    if (!known) return session.fail("No resource with given id was found");
    const bytes = data orelse return session.fail("No post data available for the request");
    const reported = try network_resources.reportedPostData(session.arena.?, bytes);
    return .{ .postData = reported.text, .base64Encoded = reported.base64 };
}

/// Network.setUserAgentOverride is Emulation.setUserAgentOverride:
/// browser_protocol.pdl declares it `redirect Emulation`, so Chrome answers
/// it with EmulationHandler::SetUserAgentOverride - the same checks, the
/// same override, its userAgentMetadata included (GH #501).
pub fn setUserAgentOverride(session: *PageSession, params: N.setUserAgentOverride.Params) !N.setUserAgentOverride.Result {
    _ = try @import("emulation.zig").setUserAgentOverride(session, .{
        .userAgent = params.userAgent,
        .acceptLanguage = params.acceptLanguage,
        .platform = params.platform,
        .userAgentMetadata = params.userAgentMetadata,
    });
    return .{};
}

/// Chrome's NetworkHandler::CanEmulateNetworkConditions: Crane supports
/// network condition emulation.
pub fn canEmulateNetworkConditions(_: *PageSession, _: N.canEmulateNetworkConditions.Params) !N.canEmulateNetworkConditions.Result {
    return .{ .result = true };
}

/// Blink's InspectorNetworkAgent::overrideNetworkState: overrides
/// navigator.onLine (navigator.connection is not shipped by Crane) and fires
/// trusted `offline` / `online` events on every window of the tab when the
/// effective online state toggles (matching Blink's
/// NetworkStateNotifier::OnNetworkStateChanged).
pub fn overrideNetworkState(session: *PageSession, params: N.overrideNetworkState.Params) !N.overrideNetworkState.Result {
    const bc = frames.navigable(session, session.tab) orelse return session.fail("Target is not a page");
    const changed = setOffLine(session, bc, @intFromPtr(session), params.offline);
    if (changed) fireOnlineOfflineEvent(session, bc, if (params.offline) "offline" else "online");
    return .{};
}

/// Chrome's NetworkHandler::EmulateNetworkConditionsByRule
/// (content/browser/devtools/protocol/network_handler.cc, Chromium
/// 157.0.8103.78; BSD, reproduced): installs the URL rules on the tab's
/// host_overrides without modifying navigator.onLine, and returns one
/// 32-uppercase-hex rule id per matchedNetworkConditions entry. Measured
/// against Chrome for Testing 157 over raw CDP (lane mcp4 probe,
/// tmp/probes/mcp4-netrules, 2:14 AM ET 2026-12-02):
/// - each non-empty urlPattern must be a URLPattern constructor string
///   url_pattern::SimpleUrlPatternMatcher takes (no base URL, no regexp
///   group), else InvalidParams `Pattern "<p>" failed to parse as a
///   URLPattern.` - before any rule is installed (probe A2-A4, A7, A9);
/// - a top-level `offline` replaces each rule's own flag
///   (`offline.has_value() ? offline.value() : GetOffline(false)`); it
///   reaches no request no rule matches (probe B2, B3, B10). Chrome also
///   hands it to SetNetworkConditions as the service worker's offline
///   state (emulateOfflineServiceWorker defaulting to it), which
///   BackgroundSyncRestorer applies only to a service-worker target's
///   background sync; this handler answers page targets alone;
/// - latency is not checked (probe A6; a negative one is no latency here);
/// - a rule with default conditions still matches, shadowing later rules
///   (each rule is its own matcher, throttling_controller.cc).
pub fn emulateNetworkConditionsByRule(session: *PageSession, params: N.emulateNetworkConditionsByRule.Params) !N.emulateNetworkConditionsByRule.Result {
    if (frames.navigable(session, session.tab) == null) return session.fail("Target is not a page");
    const arena = session.arena.?;
    // network_rules.zig compiles them, as for a worker session's.
    const compiled = try rules_mod.compileRules(session.allocator, params);
    const rules = switch (compiled) {
        .rules => |r| r,
        .bad_pattern => |p| return session.failWithCode(.invalid_params, try rules_mod.badPattern(arena, p)),
    };
    // The compiled patterns go when the call ends: the session's record
    // keeps copies of them.
    defer rules_mod.freeRules(session.allocator, rules);
    // Kept on the session, and on the tab from now on, whether Network is
    // enabled or not (State.rules).
    try session.states.Network.rules.setNetworkConditions(session.allocator, 0, rules);
    session.states.Network.by_rule = true;
    try applyRules(session);
    return .{ .ruleIds = try rules_mod.ruleIds(arena, params.matchedNetworkConditions.len) };
}

/// Chrome's deprecated Network.emulateNetworkConditions: combines
/// overrideNetworkState (updating navigator.onLine + online/offline events)
/// with a single global request rule.
pub fn emulateNetworkConditions(session: *PageSession, params: N.emulateNetworkConditions.Params) !N.emulateNetworkConditions.Result {
    const bc = frames.navigable(session, session.tab) orelse return session.fail("Target is not a page");
    if (params.latency < 0) return session.failWithCode(.invalid_params, "Latency cannot be negative");
    const owner: host_overrides.Owner = @intFromPtr(session);
    const cond = rules_mod.conditionsOf(params);
    const changed = setOffLine(session, bc, owner, params.offline);
    // The request rule goes the by-rule way (Chrome: the same
    // SetNetworkConditions, the same renderer tagging): kept on the
    // session, on the tab only while Network is enabled. navigator.onLine
    // above does not wait for it.
    const state = &session.states.Network;
    if (cond.isDefault()) {
        state.rules.freeNetworkConditions(session.allocator);
    } else {
        const one = [_]host_overrides.NetworkRule{.{ .url_pattern = "", .conditions = cond }};
        try state.rules.setNetworkConditions(session.allocator, 0, &one);
    }
    state.by_rule = false;
    // Rules by address that this one replaces go in any case.
    if (state.enabled) try applyRules(session) else dropRules(session);
    if (changed) fireOnlineOfflineEvent(session, bc, if (params.offline) "offline" else "online");
    return .{};
}

/// Dispatch a trusted `offline` or `online` Event on every live Window of the
/// tab (top-level and descendant frames). Collects navigable IDs up front and
/// re-resolves each navigable before dispatch so a listener removing an iframe
/// cannot cause a use-after-free.
fn fireOnlineOfflineEvent(session: *PageSession, root_bc: *frames.BrowsingContext, event_type: []const u8) void {
    var descendants: std.ArrayListUnmanaged(*frames.BrowsingContext) = .empty;
    defer descendants.deinit(session.allocator);
    root_bc.collectDescendants(session.allocator, &descendants) catch return;

    var nav_ids: std.ArrayListUnmanaged(u64) = .empty;
    defer nav_ids.deinit(session.allocator);
    for (descendants.items) |bc| nav_ids.append(session.allocator, bc.id) catch return;

    for (nav_ids.items) |nav_id| {
        const target_bc = frames.navigable(session, nav_id) orelse continue;
        const win_ptr = target_bc.active_window orelse continue;
        const window: *runtime.Instance = @ptrCast(@alignCast(win_ptr));
        const event = interfaces.Event.call_constructor(
            window.ctx,
            runtime.DOMString.initInterned(event_type),
            .notPassed(),
        ) catch continue;
        const generation = runtime.SlabAllocator.generationOf(event);
        defer event.releaseIfUnwrapped(generation);
        _ = dom.fire_event.dispatchTrusted(window, event) catch {};
    }
}

/// Chrome's NetworkHandler::SetExtraHTTPHeaders (network_handler.cc;
/// reproduced, BSD - algorithm only): each value a string ("Invalid header
/// value, string expected"), each name a token (net::HttpUtil::
/// IsValidHeaderName: "Invalid header name"), each value free of NUL, CR
/// and LF (IsValidHeaderValue: "Invalid header value"); then they replace
/// the session's set - none clears it - which, while Network is enabled,
/// every request of its tab's documents carries (fetch_job's start, before
/// CORS; Blink's InspectorNetworkAgent::PrepareRequest).
pub fn setExtraHTTPHeaders(session: *PageSession, params: N.setExtraHTTPHeaders.Params) !N.setExtraHTTPHeaders.Result {
    if (frames.navigable(session, session.tab) == null) return session.fail("Target is not a page");
    if (params.headers != .object) return session.failWithCode(.invalid_params, "Invalid parameters");
    const arena = session.arena.?;
    var list: std.ArrayList(host_overrides.ExtraHeader) = .empty;
    var it = params.headers.object.iterator();
    while (it.next()) |entry| {
        const value = entry.value_ptr.*;
        if (value != .string) return session.failWithCode(.invalid_params, "Invalid header value, string expected");
        if (!rules_mod.validHeaderName(entry.key_ptr.*)) return session.failWithCode(.invalid_params, "Invalid header name");
        if (!rules_mod.validHeaderValue(value.string)) return session.failWithCode(.invalid_params, "Invalid header value");
        try list.append(arena, .{ .name = entry.key_ptr.*, .value = value.string });
    }
    // The session's copy, replacing the one it had.
    const allocator = session.allocator;
    const copy = try allocator.alloc(host_overrides.ExtraHeader, list.items.len);
    @memset(copy, .{ .name = "", .value = "" });
    errdefer {
        for (copy) |header| {
            allocator.free(header.name);
            allocator.free(header.value);
        }
        allocator.free(copy);
    }
    for (list.items, copy) |from, *to| {
        to.name = try allocator.dupe(u8, from.name);
        to.value = try allocator.dupe(u8, from.value);
    }
    freeHeaders(session);
    session.states.Network.extra_headers = copy;
    if (session.states.Network.enabled) try applyHeaders(session);
    return .{};
}

// ============================================================================
// Cookies (GH #229): the page session's Browser's jar - its Profile's where
// Browsers share one (Browser.cookie_jar; lane conc1 B1b) - through
// src/devtools/cookies.zig. Chrome's NetworkHandler answers these in the
// browser process for a frame's session; the Network domain need not be
// enabled (the probe: tmp/probes/cookie1/probe1.mjs).
// ============================================================================

fn jarOf(session: *PageSession) ?*cookiestore.CookieJar {
    const browser = session.browser orelse return null;
    return browser.cookie_jar;
}

/// NetworkHandler::GetCookies: the cookies for `urls`, or - with none - for
/// the URL of the page and of each of its frames, breadth first
/// (ComputeCookieURLs: each frame's last committed URL). The page's
/// partition is its top-level document's site.
pub fn getCookies(session: *PageSession, params: N.getCookies.Params, reply: dispatch_mod.Reply(N.getCookies)) !void {
    const jar = jarOf(session) orelse return session.failWithCode(.internal_error, "Internal error");
    const arena = session.arena.?;
    const top = frames.navigable(session, session.tab);
    const top_url: ?[]const u8 = if (top) |bc| if (frames.documentOf(bc)) |document| try frames.documentUrl(arena, document) else null else null;
    const urls: []const []const u8 = params.urls orelse blk: {
        var list: std.ArrayList([]const u8) = .empty;
        var queue: std.ArrayList(*frames.BrowsingContext) = .empty;
        if (top) |bc| try queue.append(arena, bc);
        var next: usize = 0;
        while (next < queue.items.len) : (next += 1) {
            const bc = queue.items[next];
            if (frames.documentOf(bc)) |document| try list.append(arena, try frames.documentUrl(arena, document));
            for (bc.children.items) |child| {
                if (child.is_closed or child.active_window == null) continue;
                try queue.append(arena, child);
            }
        }
        break :blk list.items;
    };
    // In a process of its own the page knows the URLs, and the browser the cookies.
    if (session.link.away) |away| {
        away.cookies_of(away.context, away.line, reply.id, urls, top_url);
        return reply.drop();
    }
    reply.ok(.{ .cookies = try cookies.forUrls(arena, jar, urls, top_url) });
}

/// NetworkHandler::GetAllCookies: every cookie of the browser context.
pub fn getAllCookies(session: *PageSession, _: N.getAllCookies.Params) !N.getAllCookies.Result {
    const jar = jarOf(session) orelse return session.failWithCode(.internal_error, "Internal error");
    return .{ .cookies = try cookies.all(session.arena.?, jar) };
}

/// NetworkHandler::DeleteCookies.
pub fn deleteCookies(session: *PageSession, params: N.deleteCookies.Params) !N.deleteCookies.Result {
    const jar = jarOf(session) orelse return session.failWithCode(.internal_error, "Internal error");
    if (try cookies.delete(session.arena.?, jar, params)) |refusal| return session.failWithCode(.invalid_params, refusal.message());
    return .{};
}

/// NetworkHandler::ClearBrowserCookies: every cookie of the browser context.
pub fn clearBrowserCookies(session: *PageSession, _: N.clearBrowserCookies.Params) !N.clearBrowserCookies.Result {
    const jar = jarOf(session) orelse return session.failWithCode(.internal_error, "Internal error");
    cookies.clear(jar);
    return .{};
}

/// NetworkHandler::SetCookieControls: whether the frames of other sites have the cookies of their own that are in no partition (cookiestore/controls.zig), for every page of the browser context. Chrome
/// 160 has it "from the next load on"; here the next read goes by it.
pub fn setCookieControls(session: *PageSession, params: N.setCookieControls.Params) !N.setCookieControls.Result {
    const jar = jarOf(session) orelse return session.failWithCode(.internal_error, "Internal error");
    try jar.control(null, null, if (params.enableThirdPartyCookieRestriction) .block else .allow);
    return .{};
}

/// NetworkHandler::ClearBrowserCache: the caches of the browser context - its
/// HTTP cache and the preflights it remembers (NetworkContext.clearCaches).
/// The cookies are not among them.
pub fn clearBrowserCache(session: *PageSession, _: N.clearBrowserCache.Params) !N.clearBrowserCache.Result {
    const browser = session.browser orelse return session.failWithCode(.internal_error, "Internal error");
    const network = try browser.scope.of(fetch.network.NetworkContext);
    network.clearCaches();
    return .{};
}

pub const raw_methods = [_][]const u8{ N.setCookie.method, N.setCookies.method };

/// Network.clearBrowserCache on the session of a page that has a process of its own, on the
/// devtools thread: its browser context's caches are this process's (GitHub #691).
pub const DevtoolsThread = struct {
    const targets = @import("../targets.zig");

    pub fn clearBrowserCache(session: *targets.Session, _: N.clearBrowserCache.Params) !N.clearBrowserCache.Result {
        const remote = session.target.?.context.side.remote orelse return session.fail("Target closed");
        if (remote.profile.scope.existing(fetch.network.NetworkContext)) |network| network.clearCaches();
        return .{};
    }
};

/// Network.setCookie and Network.setCookies, whose params are read here
/// rather than as the generated types: Chrome takes a sameSite or priority
/// string it does not know as the default (cookies.Param).
pub fn dispatchRaw(session: *PageSession, arena: Allocator, command: *const json_rpc.Command) bool {
    const which: SetWhich = if (std.mem.eql(u8, command.method, N.setCookie.method))
        .set_cookie
    else if (std.mem.eql(u8, command.method, N.setCookies.method))
        .set_cookies
    else
        return false;
    const jar = jarOf(session) orelse {
        dispatch_mod.sendError(session.link, command.id, @backingInt(json_rpc.Code.internal_error), "Internal error", null);
        return true;
    };
    setCookies(session.link, jar, which, command, arena);
    return true;
}

const SetWhich = enum { set_cookie, set_cookies };

/// Network.setCookie / setCookies on `jar`, answered on `link`.
fn setCookies(link: *SessionLink, jar: *cookiestore.CookieJar, which: SetWhich, command: *const json_rpc.Command, arena: Allocator) void {
    const now_ms = @divFloor(platform.wallNow().ns_since_epoch, std.time.ns_per_ms);
    switch (which) {
        .set_cookie => {
            const param = params_reader.read(cookies.Param, arena, command.params) catch |err| {
                dispatch_mod.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", @errorName(err));
                return;
            };
            if (!param.decoded()) {
                dispatch_mod.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", null);
                return;
            }
            const outcome = cookies.make(arena, param, @intCast(now_ms)) catch |err| return internalError(link, command.id, err);
            var made = switch (outcome) {
                .made => |m| m,
                .refused => |refusal| {
                    dispatch_mod.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), refusal.message(), null);
                    return;
                },
            };
            // NetworkHandler::SetCookie's success: whether the store took it.
            const stored = cookies.store(arena, jar, &made) catch |err| return internalError(link, command.id, err);
            const reply: dispatch_mod.Reply(N.setCookie) = .{ .link = link.retain(), .id = command.id };
            reply.ok(.{ .success = stored });
        },
        .set_cookies => {
            const Params = struct { cookies: []const cookies.Param };
            const params = params_reader.read(Params, arena, command.params) catch |err| {
                dispatch_mod.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", @errorName(err));
                return;
            };
            for (params.cookies) |param| if (!param.decoded()) {
                dispatch_mod.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", null);
                return;
            };
            const accepted = cookies.setAll(arena, jar, params.cookies, @intCast(now_ms)) catch |err| return internalError(link, command.id, err);
            if (!accepted) {
                dispatch_mod.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid cookie fields", null);
                return;
            }
            const reply: dispatch_mod.Reply(N.setCookies) = .{ .link = link.retain(), .id = command.id };
            reply.ok(.{});
        },
    }
}

fn internalError(link: *SessionLink, id: i64, err: anyerror) void {
    const message: []const u8 = if (err == error.OutOfMemory) "Out of memory" else @errorName(err);
    dispatch_mod.sendError(link, id, @backingInt(json_rpc.Code.internal_error), message, null);
}

/// Whether `command` is one that `answerWithJar` answers whole: Network.getCookies with no
/// URLs is for those of the page's frames, which its Browser knows.
pub fn isOfCookies(command: *const json_rpc.Command) bool {
    for ([_][]const u8{ N.getAllCookies.method, N.deleteCookies.method, N.clearBrowserCookies.method, N.setCookie.method, N.setCookies.method, N.setCookieControls.method }) |method| {
        if (std.mem.eql(u8, command.method, method)) return true;
    }
    if (!std.mem.eql(u8, command.method, N.getCookies.method)) return false;
    return command.params == .object and command.params.object.get("urls") != null;
}

/// A crashed tab's cookie commands (GH #420), answered on the devtools
/// thread from the cookies its crash kept (browser_side.CrashKeep.jar), as
/// Chrome's NetworkHandler answers them from the browser context while the
/// renderer is gone (wpt-results/lanes/crash420/evidence/probe/
/// result2-chrome-state.txt): getCookies with no URLs has no frame to read
/// them from - none. False for any other method. `page_url`: the page's, whose partition is seen.
pub fn answerWithJar(link: *SessionLink, jar: *cookiestore.CookieJar, arena: Allocator, command: *const json_rpc.Command, page_url: ?[]const u8) bool {
    const method = command.method;
    const Which = enum { get_all, get, delete, clear, set_cookie, set_cookies, set_controls };
    const which: Which = if (std.mem.eql(u8, method, N.getAllCookies.method)) .get_all else if (std.mem.eql(u8, method, N.getCookies.method)) .get else if (std.mem.eql(u8, method, N.deleteCookies.method)) .delete else if (std.mem.eql(u8, method, N.clearBrowserCookies.method)) .clear else if (std.mem.eql(u8, method, N.setCookie.method)) .set_cookie else if (std.mem.eql(u8, method, N.setCookies.method)) .set_cookies else if (std.mem.eql(u8, method, N.setCookieControls.method)) .set_controls else return false;
    switch (which) {
        .set_cookie => setCookies(link, jar, .set_cookie, command, arena),
        .set_cookies => setCookies(link, jar, .set_cookies, command, arena),
        .get_all => {
            const listed = cookies.all(arena, jar) catch |err| return blk: {
                internalError(link, command.id, err);
                break :blk true;
            };
            const reply: dispatch_mod.Reply(N.getAllCookies) = .{ .link = link.retain(), .id = command.id };
            reply.ok(.{ .cookies = listed });
        },
        .get => {
            const params = params_reader.read(N.getCookies.Params, arena, command.params) catch |err| {
                dispatch_mod.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", @errorName(err));
                return true;
            };
            const listed = cookies.forUrls(arena, jar, params.urls orelse &.{}, page_url) catch |err| return blk: {
                internalError(link, command.id, err);
                break :blk true;
            };
            const reply: dispatch_mod.Reply(N.getCookies) = .{ .link = link.retain(), .id = command.id };
            reply.ok(.{ .cookies = listed });
        },
        .delete => {
            const params = params_reader.read(N.deleteCookies.Params, arena, command.params) catch |err| {
                dispatch_mod.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", @errorName(err));
                return true;
            };
            const refused = cookies.delete(arena, jar, params) catch |err| return blk: {
                internalError(link, command.id, err);
                break :blk true;
            };
            if (refused) |refusal| {
                dispatch_mod.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), refusal.message(), null);
                return true;
            }
            const reply: dispatch_mod.Reply(N.deleteCookies) = .{ .link = link.retain(), .id = command.id };
            reply.ok(.{});
        },
        .clear => {
            cookies.clear(jar);
            const reply: dispatch_mod.Reply(N.clearBrowserCookies) = .{ .link = link.retain(), .id = command.id };
            reply.ok(.{});
        },
        .set_controls => {
            const params = params_reader.read(N.setCookieControls.Params, arena, command.params) catch |err| {
                dispatch_mod.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", @errorName(err));
                return true;
            };
            jar.control(null, null, if (params.enableThirdPartyCookieRestriction) .block else .allow) catch |err| return blk: {
                internalError(link, command.id, err);
                break :blk true;
            };
            const reply: dispatch_mod.Reply(N.setCookieControls) = .{ .link = link.retain(), .id = command.id };
            reply.ok(.{});
        },
    }
    return true;
}

const host_overrides = @import("html").window.host_overrides;
const emulated_network = @import("html").emulated_network;
const cookiestore = @import("cookiestore");
const platform = @import("platform");
const cookies = @import("../cookies.zig");
const json_rpc = @import("../json_rpc.zig");
const dispatch_mod = @import("../dispatch.zig");
const SessionLink = @import("../outbound.zig").SessionLink;

// ============================================================================
// What the browser keeps for the tab's next page (GH #420, #691; page_domains.Kept)
// ============================================================================

/// NetworkHandler's and InspectorNetworkAgent's state: enabled with its limits,
/// the cache bypass, the blocked URLs, the extra headers and conditions rules
/// (the browser's), and the tab's offline state when this session set it. Kept
/// bodies are those of a page that is gone: gone with it.
pub const Kept = struct {
    enabled: bool = false,
    cache_disabled: bool = false,
    bypass_service_worker: bool = false,
    max_post_data_size: u64 = 0,
    max_total: u64 = network_resources.default_total_buffer_size,
    max_resource: u64 = network_resources.default_resource_buffer_size,
    extra_headers: []const Header = &.{},
    rules: []const Rule = &.{},
    by_rule: bool = false,
    blocked: N.setBlockedURLs.Params = .{},
    offline: bool = false,

    pub const Header = struct { name: []const u8, value: []const u8 };
    pub const Rule = struct { url_pattern: []const u8, conditions: rules_mod.NetworkConditions };
};

pub fn keep(session: *PageSession, arena: Allocator) Allocator.Error!Kept {
    const s = &session.states.Network;
    const extra_headers = try arena.alloc(Kept.Header, s.extra_headers.len);
    for (s.extra_headers, extra_headers) |header, *out| out.* = .{ .name = header.name, .value = header.value };
    const rules = try arena.alloc(Kept.Rule, s.rules.network_rules.items.len);
    for (s.rules.network_rules.items, rules) |rule, *out| out.* = .{ .url_pattern = rule.url_pattern, .conditions = rule.conditions };
    var kept: Kept = .{
        .enabled = s.enabled,
        .cache_disabled = s.cache_disabled,
        .bypass_service_worker = s.bypass_service_worker,
        .max_post_data_size = s.max_post_data_size,
        .extra_headers = extra_headers,
        .rules = rules,
        .by_rule = s.by_rule,
        .blocked = try s.blocked.asGiven(arena),
    };
    if (s.resources) |r| {
        kept.max_total = r.max_total;
        kept.max_resource = r.max_resource;
    }
    if (frames.navigable(session, session.tab)) |bc| {
        kept.offline = bc.host_overrides.network_state_owner == @intFromPtr(session) and bc.host_overrides.network_state_offline;
    }
    return kept;
}

pub fn restore(session: *PageSession, kept: *const Kept) void {
    restoreRules(session, kept) catch |err| log.warn("devtools: a session's network rules are not in its tab's next page: {t}", .{err});
    const s = &session.states.Network;
    s.cache_disabled = kept.cache_disabled;
    s.bypass_service_worker = kept.bypass_service_worker;
    s.max_post_data_size = kept.max_post_data_size;
    if (kept.enabled) {
        if (s.resources == null) s.resources = NetworkResources.init(session.allocator);
        s.resources.?.setLimits(kept.max_total, kept.max_resource);
        s.enabled = true;
        session.link.hearNetwork(true);
        if (s.extra_headers.len > 0) applyHeaders(session) catch {};
    }
    if (s.rules.network_rules.items.len > 0 and (kept.enabled or s.by_rule)) applyRules(session) catch {};
    if (kept.offline) if (frames.navigable(session, session.tab)) |bc| {
        _ = setOffLine(session, bc, @intFromPtr(session), true);
    };
}

/// The headers, the conditions and the blocked addresses, each compiled anew from
/// what the client gave.
fn restoreRules(session: *PageSession, kept: *const Kept) !void {
    const allocator = session.allocator;
    const s = &session.states.Network;
    const extra_headers = try allocator.alloc(host_overrides.ExtraHeader, kept.extra_headers.len);
    @memset(extra_headers, .{ .name = "", .value = "" });
    freeHeaders(session);
    s.extra_headers = extra_headers;
    for (kept.extra_headers, extra_headers) |header, *out| {
        out.name = try allocator.dupe(u8, header.name);
        out.value = try allocator.dupe(u8, header.value);
    }

    const rules = try allocator.alloc(rules_mod.NetworkRule, kept.rules.len);
    @memset(rules, .{});
    defer rules_mod.freeRules(allocator, rules);
    for (kept.rules, rules) |rule, *out| {
        out.url_pattern = rule.url_pattern;
        out.conditions = rule.conditions;
        if (rule.url_pattern.len > 0) out.matcher = try rules_mod.PatternMatcher.create(allocator, rule.url_pattern);
    }
    try s.rules.setNetworkConditions(allocator, 0, rules);
    s.by_rule = kept.by_rule;

    switch (try rules_mod.BlockedUrls.read(allocator, kept.blocked)) {
        .list => |list| {
            s.blocked.deinit(allocator);
            s.blocked = list;
        },
        .bad_pattern => return error.ParseFailed,
    }
}

//! What a realm's navigator reports that a host may have changed (window/host_overrides.zig): a Window's is its tab's, which an
//! automation client sets while the page runs, and a worker's the copy it was made with (html.worker_host). One place for the
//! impls of the navigator's mixins, which each read some of it. Every text is BORROWED, for the read.

const runtime = @import("runtime");
const dom = @import("dom");
const platform_mod = @import("platform");
const user_agent_mod = @import("fetch").internal.user_agent;
const worker_host = @import("../worker_host.zig");
const HostOverrides = @import("html_core").window.host_overrides.HostOverrides;

/// The overrides of the tab that shows `realm`'s Window; null for a Window no browsing context shows, and for a realm that has
/// none - a worker's, whose thread the browsing contexts are not on.
pub fn tabOverrides(realm: runtime.Context) ?*const HostOverrides {
    if (realm.isWorker() or realm.isWorklet()) return null;
    const record = realm.getRealm() orelse return null;
    const window: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return null));
    const context = dom.browser_state.browsingContextOf(window) orelse return null;
    return &context.getTop().host_overrides;
}

/// HTML 8.9.1.1 userAgent: the override, else "this's relevant settings object's environment default `User-Agent` value" (its
/// Browser's).
pub fn userAgent(realm: runtime.Context) []const u8 {
    if (tabOverrides(realm)) |overrides| {
        if (overrides.user_agent) |user_agent| return user_agent;
    } else if (worker_host.userAgentOverrideOfRealm(realm)) |snapshot| {
        if (snapshot.user_agent) |user_agent| return user_agent;
    }
    const network = dom.browser_state.networkOf(realm) orelse return user_agent_mod.default_user_agent;
    return network.userAgent();
}

/// HTML 8.9.1.1 platform: the override, else the name of the platform Crane was compiled for.
pub fn platform(realm: runtime.Context) []const u8 {
    if (tabOverrides(realm)) |overrides| {
        if (overrides.platform) |name| return name;
    } else if (worker_host.userAgentOverrideOfRealm(realm)) |snapshot| {
        if (snapshot.platform) |name| return name;
    }
    return platform_mod.identity.navigator_platform.slice();
}

/// The metadata User-Agent Client Hints give a script (UA-CH 4.1): the override's - empty for one that carries none - else Crane's.
pub fn userAgentMetadata(realm: runtime.Context) *const user_agent_mod.Metadata {
    if (tabOverrides(realm)) |overrides| return overrides.reportedUserAgentMetadata();
    if (worker_host.userAgentOverrideOfRealm(realm)) |snapshot| return snapshot.reportedUserAgentMetadata();
    return &user_agent_mod.own_metadata;
}

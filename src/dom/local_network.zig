//! What a page may ask of the network around this machine, and of the machine itself: Local Network Access (GitHub #1168).
//!
//! A router's page, a printer, a developer's database and another browser's debugging port trust whoever reaches them, and a page of the public
//! web that Crane opens could. Local Network Access 3.1.1 "Local Network Access check" asks five things of a request: the address that it goes
//! to, the address space that its page came from, whether the page is a secure context, whether its permissions policy lets it, and the
//! permission. The address is known on the network's thread, once there is a connection. The rest is known here, on the agent's thread, as the
//! request is made: `reachOf` answers for each address space that the address can turn out to be in, and the request takes the answers along
//! (fetch.network.address_space.Reach).
//!
//! Nobody is asked. Where Chrome with a window shows a prompt, a permission that is not granted is a refusal, as in headless Chrome: a client
//! grants it (CDP `Browser.grantPermissions`, WebDriver's Set Permission), or an operator lets every page through
//! (NetworkContext.local_network).
//!
//! lint-impls: hook for Permissions
const std = @import("std");
const runtime = @import("runtime");
const fetch = @import("fetch");
const hook = @import("hook.zig");
const global_settings = @import("global_settings.zig");
const policy_containers = @import("policy_containers.zig");

pub const Reach = fetch.network.address_space.Reach;

/// The two powerful features of Local Network Access 2.6.
pub const Permission = enum { local_network, loopback_network };

/// Whether `permission` is granted to the settings object of `global`, its state being the Browser's (Permissions 5.1): the Permissions
/// interface's to answer.
pub const Granted = *const fn (global: *runtime.Instance, permission: Permission) error{OutOfMemory}!bool;

// process-wide: a hook, written once by crane.Process while it starts (process_start.zig) and read-only after; the Permissions interface's answer is the same function for every instance and thread
var granted: hook.Hook(?Granted) = .init(null);

pub fn install(answer: Granted) void {
    granted.install(answer);
}

/// What the requests of `global`'s settings object may reach.
///
/// Step 5: a page is held back from what is less public than where it came from. Crane, as Chrome, holds the pages of the public web alone, and
/// lets one of the local network go to this machine too (docs/deviations.md): a developer's page that is opened by its address on the network
/// calls what runs beside it on localhost.
pub fn reachOf(global: *runtime.Instance) error{OutOfMemory}!Reach {
    const settings = global_settings.of(global) orelse return .all;
    // Step 3: "If request's policy container is null, then return null."
    if (spaceOf(global) != .public) return .all;
    const network = @import("browser_state.zig").networkOf(global.ctx) orelse return .all;
    if (network.local_network == .allow) return .all;
    return .{ .local = try allows(global, settings, .local_network), .loopback = try allows(global, settings, .loopback_network) };
}

/// `reachOf` the global of `realm`, for a request that is made on another thread than its client's.
pub fn reachOfRealm(realm: runtime.Context) error{OutOfMemory}!Reach {
    return reachOf(global_settings.liveGlobalOf(realm) orelse return .all);
}

/// The IP address space that `global`'s document or worker came from (PolicyContainer.address_space).
pub fn spaceOf(global: *runtime.Instance) ?fetch.network.address_space.AddressSpace {
    const settings = global_settings.of(global) orelse return null;
    const container = (settings.policy_container orelse return null)(global) orelse return null;
    return container.address_space;
}

/// Steps 5.2 and 5.4 to 5.13, the permission first: few pages have it, and the rest is asked of those.
fn allows(global: *runtime.Instance, settings: global_settings.Settings, permission: Permission) error{OutOfMemory}!bool {
    const isGranted = granted.get() orelse return false;
    if (!try isGranted(global, permission)) return false;
    if (!settings.is_secure_context(global)) return false;
    // Step 5.9. A worker has no permissions policy of its own yet
    // (w3c/webappsec-permissions-policy#207): the permission alone decides, as in Chrome, where the text refuses a service worker everything.
    const document = (settings.associated_document orelse return true)(global) orelse return true;
    return policy_containers.allowedToUse(document, switch (permission) {
        .local_network => .local_network,
        .loopback_network => .loopback_network,
    }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => false,
    };
}

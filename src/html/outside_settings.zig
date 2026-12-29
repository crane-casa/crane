//! What a shared worker takes of the settings object of whoever asks for it - "outside settings" (HTML 10.2.4 "run a worker"), as plain data: read
//! in that realm, on its thread, and good for the worker's thread, and for another process where each page has one of its own (GitHub #691,
//! shared_workers_away.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const dom = @import("dom");
const fetch = @import("fetch");
const http_fetch = fetch.algorithms.http_fetch;
const worker_host = @import("worker_host.zig");
const PolicyContainer = fetch.internal.PolicyContainer;
const WirePolicyContainer = fetch.internal.WirePolicyContainer;
const AddressReach = fetch.network.address_space.Reach;
const PageElsewhere = @import("worker_inspection.zig").PageElsewhere;

/// Every slice BORROWED, of an arena as a rule.
pub const OutsideSettings = struct {
    /// Its origin, and its storage key for non-storage purposes, serialized.
    origin: []const u8,
    storage_key: []const u8,
    referrer_source: ?[]const u8 = null,
    /// Null: its global keeps no policies.
    policies: ?WirePolicyContainer = null,
    has_cross_site_ancestor: bool = false,
    reach: Reach = .{},
    /// Whether its policies upgrade insecure requests (Upgrade Insecure Requests 3.3).
    upgrades_insecure_requests: bool = false,
    /// What a client gave its tab: the user agent, the languages, the headers, and what its network rules come to for the worker's script.
    user_agent: ?[]const u8 = null,
    accept_language: ?[]const u8 = null,
    extra_headers: []const http_fetch.ExtraHeader = &.{},
    network_conditions: http_fetch.NetworkConditions = .{},
    /// Its tab, by its number; null: none.
    traversable: ?u64 = null,
    time_zone: ?[]const u8 = null,
    locale: ?[]const u8 = null,
    is_off_line: bool = false,
    /// The network partition of its requests (Fetch 2.7).
    top_level_site: ?[]const u8 = null,
    partition: Partition = .{},
    is_secure_context: bool = false,
    prohibits_mixed_security_contexts: bool = false,
    /// Whether the request for the script says `Sec-GPC` (dom.privacy_control).
    privacy_control: bool = false,
    /// Its frame, as DevTools names it: the number, and, of a page in another process, the half that its process has. The browser says that
    /// one, whatever the page's process does (shared_workers_away.zig).
    frame: u64 = 0,
    frame_token: ?u64 = null,

    /// What it may reach of the local network (address_space.Reach, whose bits no message may choose).
    pub const Reach = struct {
        local: bool = true,
        loopback: bool = true,
        named: @FieldType(AddressReach, "named") = .none,

        fn of(reach: AddressReach) Reach {
            return .{ .local = reach.local, .loopback = reach.loopback, .named = reach.named };
        }

        pub fn value(self: Reach) AddressReach {
            return .{ .local = self.local, .loopback = self.loopback, .named = self.named };
        }
    };

    /// The storage key partition that the worker has with it (worker_host.creatorStoragePartition).
    pub const Partition = struct {
        top_level_site: ?[]const u8 = null,
        has_cross_site_ancestor: bool = false,
        top_level_nonce: ?u128 = null,
        origin_nonce: ?u128 = null,
    };

    /// Those of `realm`, on its thread, for a worker whose constructor URL is `url`. The arena's, or borrowed of the realm for the call.
    pub fn of(arena: Allocator, realm: runtime.Context, origin: []const u8, storage_key: []const u8, url: []const u8) error{OutOfMemory}!OutsideSettings {
        const overrides = @import("user_agent_override.zig").ofRealm(realm);
        const partition = try worker_host.creatorStoragePartition(arena, realm, url);
        const tab = worker_host.tabOf(realm);
        const policies = worker_host.creatorPolicyContainer(realm);
        return .{
            .origin = origin,
            .storage_key = storage_key,
            .referrer_source = worker_host.creatorReferrerSource(realm),
            .policies = if (policies) |container| try WirePolicyContainer.of(arena, container) else null,
            .upgrades_insecure_requests = if (policies) |container| container.upgradesInsecureRequests() else false,
            .has_cross_site_ancestor = worker_host.creatorHasCrossSiteAncestor(realm),
            .reach = .of(try dom.local_network.reachOfRealm(realm)),
            .user_agent = overrides.user_agent,
            .accept_language = overrides.accept_language,
            .extra_headers = overrides.extra_headers,
            .network_conditions = try fetch.internal.request.resolveNetworkConditions(arena, overrides.network_rules, url),
            .traversable = overrides.traversable,
            .time_zone = if (tab.region.time_zone) |name| try arena.dupe(u8, name.slice()) else null,
            .locale = if (tab.region.locale) |name| try arena.dupe(u8, name.slice()) else null,
            .is_off_line = tab.is_off_line,
            .top_level_site = try worker_host.ownerTopLevelSite(arena, realm),
            .partition = .{ .top_level_site = partition.top_level_site, .has_cross_site_ancestor = partition.has_cross_site_ancestor, .top_level_nonce = partition.top_level_nonce, .origin_nonce = partition.origin_nonce },
            .is_secure_context = worker_host.ownerIsSecureContext(realm),
            .prohibits_mixed_security_contexts = try worker_host.ownerProhibitsMixedSecurityContexts(realm),
            .privacy_control = dom.privacy_control.ofRealm(realm),
            .frame = worker_host.ownerDevtools(realm).frame,
        };
    }

    /// Null: it is of this process, or no tab's.
    pub fn pageElsewhere(self: *const OutsideSettings) ?PageElsewhere {
        return .{ .tab = self.traversable orelse return null, .frame_token = self.frame_token orelse return null };
    }

    /// Its policy container, all of it `allocator`'s; null: it has none. OWNED.
    pub fn policyContainer(self: *const OutsideSettings, allocator: Allocator) error{OutOfMemory}!?PolicyContainer {
        return if (self.policies) |*policies| try policies.make(allocator) else null;
    }
};

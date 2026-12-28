//! A policy container as another process has it (GitHub #691): what `PolicyContainer.clone` makes a copy of, as plain data. For what a page's
//! process makes in another one: a shared worker, whose script is fetched under its creator's policies and which has them for its own where its script
//! is a `data:` or `blob:` URL's.
//!
//! A policy crosses as its serialization, which the other process parses, as "a copy of policy" does in one process (csp.parsing.copyPolicy).

const std = @import("std");
const Allocator = std.mem.Allocator;
const csp = @import("csp");
const policy_container = @import("policy_container.zig");
const PolicyContainer = policy_container.PolicyContainer;
const IntegrityPolicy = policy_container.IntegrityPolicy;

const WireOrigin = struct {
    scheme: []const u8,
    host: []const u8,
    port: ?u16,

    fn of(origin: ?csp.Origin) ?WireOrigin {
        const its = origin orelse return null;
        return .{ .scheme = its.scheme, .host = its.host, .port = its.port };
    }
};

/// One policy of a CSP list.
pub const WirePolicy = struct {
    text: []const u8,
    disposition: csp.PolicyDisposition,
    source: csp.PolicySource,
    self_origin: ?WireOrigin,
    delivery_url: ?[]const u8,

    /// `policy` for another process: the arena's, and borrowed of it.
    pub fn of(arena: Allocator, policy: *const csp.Policy) Allocator.Error!WirePolicy {
        return .{
            .text = csp.parsing.serializePolicy(arena, policy) catch return error.OutOfMemory,
            .disposition = policy.disposition,
            .source = policy.source,
            .self_origin = .of(policy.self_origin),
            .delivery_url = policy.delivery_url,
        };
    }

    /// The policy, in the arena and borrowed of this.
    pub fn parse(self: *const WirePolicy, arena: Allocator) Allocator.Error!csp.Policy {
        var policy = csp.parsing.parseSerializedCSP(arena, self.text, self.source, self.disposition) catch return error.OutOfMemory;
        if (self.self_origin) |origin| policy.self_origin = .createBorrowed(origin.scheme, origin.host, origin.port);
        if (self.delivery_url) |url| policy.delivery_url = try arena.dupe(u8, url);
        return policy;
    }
};

pub const WirePolicyContainer = struct {
    policies: []const WirePolicy,
    self_origin: ?WireOrigin,
    unenforceable: bool,
    embedder_policy: policy_container.EmbedderPolicy,
    referrer_policy: policy_container.ReferrerPolicy,
    address_space: @FieldType(PolicyContainer, "address_space"),
    upgrades_insecure_requests: bool,
    upgraded_navigations: []const Tuple,
    integrity: ?WireIntegrity,
    integrity_report_only: ?WireIntegrity,

    const Tuple = struct { host: []const u8, port: ?u16 };
    const WireIntegrity = struct { inline_source: bool, block_script: bool, block_style: bool, endpoints: []const []const u8 };

    /// `container` for another process: the arena's, and borrowed of it.
    pub fn of(arena: Allocator, container: *const PolicyContainer) Allocator.Error!WirePolicyContainer {
        const policies = try arena.alloc(WirePolicy, container.csp_list.policies.items.len);
        for (policies, container.csp_list.policies.items) |*out, *policy| out.* = try .of(arena, policy);
        const navigations = try arena.alloc(Tuple, container.inherited_upgrade_insecure_navigations.len);
        for (navigations, container.inherited_upgrade_insecure_navigations) |*out, tuple| out.* = .{ .host = tuple.host, .port = tuple.port };
        return .{
            .policies = policies,
            .self_origin = .of(container.csp_list.self_origin),
            .unenforceable = container.csp_list.unenforceable,
            .embedder_policy = container.embedderPolicy().*,
            .referrer_policy = container.referrer_policy,
            .address_space = container.address_space,
            .upgrades_insecure_requests = container.inherited_upgrade_insecure_requests,
            .upgraded_navigations = navigations,
            .integrity = integrityOf(container.integrity_policy),
            .integrity_report_only = integrityOf(container.integrity_policy_report_only),
        };
    }

    fn integrityOf(policy: ?*const IntegrityPolicy) ?WireIntegrity {
        const its = policy orelse return null;
        return .{ .inline_source = its.inline_source, .block_script = its.block_script, .block_style = its.block_style, .endpoints = its.endpoints.items };
    }

    /// The container, all of it `allocator`'s: OWNED.
    pub fn make(self: *const WirePolicyContainer, allocator: Allocator) Allocator.Error!PolicyContainer {
        // What it borrows of the message is copied by the clone.
        var scratch: std.heap.ArenaAllocator = .init(allocator);
        defer scratch.deinit();
        var said = self.borrowed(scratch.allocator()) catch return error.OutOfMemory;
        return said.clone(allocator);
    }

    fn borrowed(self: *const WirePolicyContainer, arena: Allocator) !PolicyContainer {
        var container: PolicyContainer = .init(arena);
        container.csp_list.unenforceable = self.unenforceable;
        if (self.self_origin) |its| container.csp_list.self_origin = .createBorrowed(its.scheme, its.host, its.port);
        for (self.policies) |*its| try container.csp_list.append(try its.parse(arena));
        try container.setEmbedderPolicy(try self.embedder_policy.clone(arena));
        container.referrer_policy = self.referrer_policy;
        container.address_space = self.address_space;
        container.inherited_upgrade_insecure_requests = self.upgrades_insecure_requests;
        const navigations = try arena.alloc(std.meta.Elem(@FieldType(PolicyContainer, "inherited_upgrade_insecure_navigations")), self.upgraded_navigations.len);
        for (navigations, self.upgraded_navigations) |*out, tuple| out.* = .{ .host = tuple.host, .port = tuple.port };
        container.inherited_upgrade_insecure_navigations = navigations;
        container.integrity_policy = try integrityFrom(arena, self.integrity);
        container.integrity_policy_report_only = try integrityFrom(arena, self.integrity_report_only);
        return container;
    }

    fn integrityFrom(arena: Allocator, said: ?WireIntegrity) Allocator.Error!?*IntegrityPolicy {
        const its = said orelse return null;
        const policy = try arena.create(IntegrityPolicy);
        policy.* = .{ .allocator = arena, .inline_source = its.inline_source, .block_script = its.block_script, .block_style = its.block_style };
        try policy.endpoints.appendSlice(arena, its.endpoints);
        return policy;
    }
};

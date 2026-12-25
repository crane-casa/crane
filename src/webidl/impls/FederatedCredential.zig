//! Implementation for FederatedCredential interface
//!
//! Credential Management Level 1 4.1: the account that a page's user has with an identity provider (credentials.stored).

const credentials = @import("credentials");
const dictionaries = @import("dictionaries");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const std = @import("std");

pub const State = interfaces.FederatedCredential.State;

/// 4.1 `provider` and `protocol` (credentials.stored.Provider); copied.
pub const construction_args = .{"federated"};

pub const InternalState = struct {
    pub const embedded_in_state = true;

    /// OWNED, both.
    provider: []const u8 = "",
    protocol: ?[]const u8 = null,
};
const Own = runtime.OwnState(State, InternalState);

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, args: anytype) !void {
    if (comptime !@hasField(@TypeOf(args), "federated")) {
        Own.createFor(Made, instance).* = .{};
        return;
    }
    const allocator = runtime.allocatorOf(instance);
    const given: credentials.stored.Provider = args.federated;
    const provider = try allocator.dupe(u8, given.provider);
    errdefer allocator.free(provider);
    const protocol = if (given.protocol) |protocol| try allocator.dupe(u8, protocol) else null;
    // (Nothing fails from here on.)
    Own.createFor(Made, instance).* = .{ .provider = provider, .protocol = protocol };
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const own = Own.get(instance) orelse return;
    runtime.allocatorOf(instance).free(own.provider);
    if (own.protocol) |protocol| runtime.allocatorOf(instance).free(protocol);
    Own.remove(instance);
}

pub fn call_constructor(ctx: runtime.Context, data: dictionaries.FederatedCredentialInit) !*runtime.Instance {
    return credentials.stored.federatedOfData(ctx, data);
}

pub fn get_provider(instance: *runtime.Instance) anyerror!runtime.USVString {
    return instance.ctx.allocator.dupe(u8, (Own.get(instance) orelse return error.InvalidStateError).provider);
}

/// "If the value is null, then the protocol can be inferred from the provider."
pub fn get_protocol(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    const own = Own.get(instance) orelse return error.InvalidStateError;
    return .initOwned(try instance.ctx.allocator.dupe(u8, own.protocol orelse return null));
}

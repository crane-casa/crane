//! Implementation for FederatedCredential interface
//!
//! Credential Management Level 1 4.1: the account that a page's user has with an identity provider (credentials.stored).

const credentials = @import("credentials");
const dictionaries = @import("dictionaries");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const std = @import("std");

pub const State = interfaces.FederatedCredential.State;

pub const InternalState = struct {
    pub const embedded_in_state = true;

    /// OWNED, both.
    provider: []const u8 = "",
    protocol: ?[]const u8 = null,
};
const Own = runtime.OwnState(State, InternalState);

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, _: anytype) !void {
    Own.createFor(Made, instance).* = .{};
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const own = Own.get(instance) orelse return;
    runtime.allocatorOf(instance).free(own.provider);
    if (own.protocol) |protocol| runtime.allocatorOf(instance).free(protocol);
    Own.remove(instance);
}

/// 4.2, "Create a FederatedCredential from FederatedCredentialInit".
pub fn call_constructor(instance: *runtime.Instance, data: dictionaries.FederatedCredentialInit) !void {
    try credentials.stored.checkFederated(data);
    try credentials.user_data.begin(instance, .{ .id = data.base.id, .type = "federated", .name = data.name orelse "", .icon_url = data.iconURL orelse "" });
    const own = Own.get(instance) orelse return error.InvalidStateError;
    own.provider = try runtime.allocatorOf(instance).dupe(u8, data.provider);
    own.protocol = if (data.protocol) |protocol| try runtime.allocatorOf(instance).dupe(u8, protocol.asSlice()) else null;
}

pub fn get_provider(instance: *runtime.Instance) anyerror!runtime.USVString {
    return instance.ctx.allocator.dupe(u8, (Own.get(instance) orelse return error.InvalidStateError).provider);
}

/// "If the value is null, then the protocol can be inferred from the provider."
pub fn get_protocol(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    const own = Own.get(instance) orelse return error.InvalidStateError;
    return .initOwned(try instance.ctx.allocator.dupe(u8, own.protocol orelse return null));
}

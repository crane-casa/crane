//! Implementation for PasswordCredential interface
//!
//! Credential Management Level 1 3.2: what a page made of a password that its user typed in (credentials.stored).

const credentials = @import("credentials");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const std = @import("std");
const PasswordCredential = interfaces.PasswordCredential;

pub const State = PasswordCredential.State;

pub const InternalState = struct {
    pub const embedded_in_state = true;

    /// OWNED.
    password: []const u8 = "",
};
const Own = runtime.OwnState(State, InternalState);

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, _: anytype) !void {
    Own.createFor(Made, instance).* = .{};
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const own = Own.get(instance) orelse return;
    runtime.allocatorOf(instance).free(own.password);
    Own.remove(instance);
}

/// PasswordCredential(data) and PasswordCredential(form): 3.3.5 and 3.3.4.
pub fn call_constructor(instance: *runtime.Instance, args: PasswordCredential.ConstructorArgs) !void {
    var arena: std.heap.ArenaAllocator = .init(instance.ctx.allocator);
    defer arena.deinit();
    const data = try credentials.stored.passwordData(arena.allocator(), instance.ctx, args);
    try credentials.user_data.begin(instance, .{ .id = data.base.id, .type = "password", .name = data.name orelse "", .icon_url = data.iconURL orelse "" });
    const own = Own.get(instance) orelse return error.InvalidStateError;
    own.password = try runtime.allocatorOf(instance).dupe(u8, data.password);
}

pub fn get_password(instance: *runtime.Instance) anyerror!runtime.USVString {
    return instance.ctx.allocator.dupe(u8, (Own.get(instance) orelse return error.InvalidStateError).password);
}

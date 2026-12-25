//! Implementation for PasswordCredential interface
//!
//! Credential Management Level 1 3.2: what a page made of a password that its user typed in (credentials.stored).

const credentials = @import("credentials");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const std = @import("std");
const PasswordCredential = interfaces.PasswordCredential;

pub const State = PasswordCredential.State;

/// 3.2 `password`; copied.
pub const construction_args = .{"password"};

pub const InternalState = struct {
    pub const embedded_in_state = true;

    /// OWNED.
    password: []const u8 = "",
};
const Own = runtime.OwnState(State, InternalState);

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, args: anytype) !void {
    const password: []const u8 = if (comptime @hasField(@TypeOf(args), "password")) try runtime.allocatorOf(instance).dupe(u8, args.password) else "";
    Own.createFor(Made, instance).* = .{ .password = password };
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const own = Own.get(instance) orelse return;
    runtime.allocatorOf(instance).free(own.password);
    Own.remove(instance);
}

/// PasswordCredential(form) and PasswordCredential(data).
pub fn call_constructor(ctx: runtime.Context, args: PasswordCredential.ConstructorArgs) !*runtime.Instance {
    return switch (args) {
        .HTMLFormElement => |form| credentials.stored.passwordOfForm(ctx, form),
        .PasswordCredentialData => |data| credentials.stored.passwordOfData(ctx, data),
    };
}

pub fn get_password(instance: *runtime.Instance) anyerror!runtime.USVString {
    return instance.ctx.allocator.dupe(u8, (Own.get(instance) orelse return error.InvalidStateError).password);
}

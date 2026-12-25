//! lint-impls: hook for Credential
//! What a Credential keeps for the interfaces that are made of it (Credential Management 1 2.2 and 2.2.1): the constructors of a password's
//! and of a federated credential say all of it, and CredentialUserData's members read the name and the icon.

const dom = @import("dom");
const runtime = @import("runtime");
const client = @import("client.zig");

/// BORROWED, the credential's own.
pub const UserData = struct { name: []const u8, icon_url: []const u8 };

pub const Hooks = struct {
    /// Keeps a copy of `given` in a credential that has nothing yet. What is kept at an error goes with the object.
    begin: *const fn (credential: *runtime.Instance, given: client.Credential) anyerror!void,
    of: *const fn (credential: *runtime.Instance) ?UserData,
};

/// Process-wide, written once at start-up (hook.zig).
var hooks: dom.Hook(?Hooks) = .init(null);

pub fn install(of_credential: Hooks) void {
    hooks.install(of_credential);
}

pub fn begin(credential: *runtime.Instance, given: client.Credential) !void {
    return (hooks.get() orelse return error.InvalidStateError).begin(credential, given);
}

pub fn of(credential: *runtime.Instance) ?UserData {
    return (hooks.get() orelse return null).of(credential);
}

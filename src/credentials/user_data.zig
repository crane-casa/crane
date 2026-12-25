//! lint-impls: hook for Credential
//! What a CredentialUserData has (Credential Management 1 2.2.1), which a password's and a federated credential keep with their id.

const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");

/// BORROWED, the credential's own.
pub const UserData = struct { name: []const u8, icon_url: []const u8 };
pub const Of = *const fn (credential: *runtime.Instance) ?UserData;

/// Process-wide, written once at start-up (hook.zig).
var user_data: dom.hook.Hook(?Of) = .init(null);

pub fn install(of_credential: Of) void {
    user_data.install(of_credential);
}

pub fn of(credential: *runtime.Instance) ?UserData {
    return (user_data.get() orelse return null)(credential);
}

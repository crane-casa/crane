//! Implementation for CredentialUserData interface
//!
//! Credential Management Level 1 2.2.1: what a credential says of its user, which Credential keeps (credentials.user_data).

const credentials = @import("credentials");
const interfaces = @import("interfaces");
const runtime = @import("runtime");

pub const State = interfaces.CredentialUserData.State;
pub const InternalState = struct {};

/// 2.2.1 `name`: "a name associated with the credential", for a chooser.
pub fn get_name(instance: *runtime.Instance) anyerror!runtime.USVString {
    // The binding frees the string it is handed.
    return instance.ctx.allocator.dupe(u8, (credentials.user_data.of(instance) orelse return error.InvalidStateError).name);
}

/// 2.2.1 `iconURL`: "a URL pointing to an image for the credential".
pub fn get_iconURL(instance: *runtime.Instance) anyerror!runtime.USVString {
    return instance.ctx.allocator.dupe(u8, (credentials.user_data.of(instance) orelse return error.InvalidStateError).icon_url);
}

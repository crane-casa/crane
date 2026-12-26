//! Implementation for Credential interface
//!
//! Credential Management Level 1 2.2: a credential's id, its interface
//! object's [[type]] slot - "public-key", "password" or "federated" - and the
//! name and the icon of its user (2.2.1, credentials.user_data). A public key's
//! are given when the object is made (construction argument `credential`), the
//! two others' by their constructors.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const engine = @import("engine");
const credentials = @import("credentials");
const Credential = interfaces.Credential;

pub const State = Credential.State;

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
};

/// The construction argument: a credentials.client.Credential.
pub const construction_args = .{"credential"};

pub const InternalState = struct {
    pub const embedded_in_state = true;

    /// 2.2 `id`: for a PublicKeyCredential, the base64url encoding of its
    /// [[identifier]] (WebAuthn 5.1). OWNED, as the two below.
    id: []const u8 = "",
    /// The interface object's [[type]], static; null for an object that was
    /// made with no credential.
    type: ?[]const u8 = null,
    /// 2.2.1, "" for a credential that has none of the two.
    name: []const u8 = "",
    icon_url: []const u8 = "",
};
const Own = runtime.OwnState(State, InternalState);

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, args: anytype) !void {
    if (comptime !@hasField(@TypeOf(args), "credential")) {
        Own.createFor(Made, instance).* = .{};
        return;
    }
    const given: credentials.client.Credential = args.credential;
    const allocator = runtime.allocatorOf(instance);
    const id = try allocator.dupe(u8, given.id);
    errdefer allocator.free(id);
    const name = try allocator.dupe(u8, given.name);
    errdefer allocator.free(name);
    const icon_url = try allocator.dupe(u8, given.icon_url);
    // (Nothing fails from here on.)
    Own.createFor(Made, instance).* = .{ .id = id, .type = given.type, .name = name, .icon_url = icon_url };
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const own = Own.get(instance) orelse return;
    const allocator = runtime.allocatorOf(instance);
    allocator.free(own.id);
    allocator.free(own.name);
    allocator.free(own.icon_url);
    Own.remove(instance);
}

/// The hooks this impl owns: what a credential is made with, and what CredentialUserData's members say.
pub fn installHooks() void {
    credentials.user_data.install(.{ .begin = &begin, .of = &userDataOf });
}

fn begin(instance: *runtime.Instance, given: credentials.client.Credential) anyerror!void {
    const own = Own.get(instance) orelse return error.InvalidStateError;
    const allocator = runtime.allocatorOf(instance);
    own.type = given.type;
    own.id = try allocator.dupe(u8, given.id);
    own.name = try allocator.dupe(u8, given.name);
    own.icon_url = try allocator.dupe(u8, given.icon_url);
}

fn userDataOf(instance: *runtime.Instance) ?credentials.user_data.UserData {
    const own = Own.get(instance) orelse return null;
    return .{ .name = own.name, .icon_url = own.icon_url };
}

/// Getter for id.
pub fn get_id(instance: *runtime.Instance) anyerror!runtime.USVString {
    const own = Own.get(instance) orelse return error.InvalidStateError;
    // The binding frees the string it is handed.
    return instance.ctx.allocator.dupe(u8, own.id);
}

/// Getter for type: the interface object's [[type]].
pub fn get_type(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const own = Own.get(instance) orelse return error.InvalidStateError;
    return runtime.DOMString.initInterned(own.type orelse return error.InvalidStateError);
}

/// Credential.isConditionalMediationAvailable(): Credential's default
/// resolves with false (2.2).
pub fn call_static_isConditionalMediationAvailable(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const realm = engine.currentRealm() orelse instance.ctx;
    return (try engine.createResolvedPromise(realm, runtime.JSValue.fromBoolean(false))).take();
}

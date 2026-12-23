//! What an operation in codegen's held_results.zig answers its binding
//! (GitHub #598).

const Instance = @import("instance.zig").Instance;

/// The object the operation returns, in one of two forms script cannot tell
/// apart.
pub const HeldResult = union(enum) {
    /// An object that is nothing but the platform object it is of - the
    /// operation's argument, BORROWED: the engine keeps that object's wrapper
    /// in the new object and makes nothing native. Its members are the
    /// interface's `held` ones, functions of this instance.
    of: *Instance,
    /// An object that keeps more: an instance of its interface, OWNED by the
    /// call as every new object an operation returns.
    instance: *Instance,
};

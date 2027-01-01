//! Implementation for FileSystemHandle interface (File System 2.2): a locator, which its two heirs have here (src/fs/handles.zig).
//!
//! Spec: https://fs.spec.whatwg.org/#api-filesystemhandle

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const handles = @import("fs").handles;

pub const State = interfaces.FileSystemHandle.State;
pub const InternalState = handles.Locator;

pub const ImplError = error{
    NotImplemented,
};

pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    return runtime.Instance.init(allocator, StateType, vtable, ctx);
}

pub fn deinit(instance: *runtime.Instance) void {
    handles.deinit(instance);
}

/// The steps of a realm that is at its end are heard by nobody.
pub fn installHooks() void {
    @import("dom").unloading_cleanup.install(&@import("fs").environmentEnded);
}

/// Getter for kind (2.2): "this's locator's kind".
pub fn get_kind(instance: *runtime.Instance) anyerror!enums.FileSystemHandleKind {
    const locator = handles.locatorOf(instance) orelse return error.InvalidStateError;
    return switch (locator.kind) {
        .file => ._file_,
        .directory => ._directory_,
    };
}

/// Getter for name (2.2). OWNED by the binding, as every USVString result.
pub fn get_name(instance: *runtime.Instance) anyerror!runtime.USVString {
    return instance.ctx.allocator.dupe(u8, try handles.nameOf(instance));
}

/// Operation: isSameEntry (2.2.1)
pub fn call_isSameEntry(instance: *runtime.Instance, other: *runtime.Instance) anyerror!runtime.JSValue {
    return handles.isSameEntry(instance, other);
}

/// Operation: move(name), in no standard yet (specs/supplementary/file-system-move.idl)
pub fn call_move(instance: *runtime.Instance, name: runtime.USVString) anyerror!runtime.JSValue {
    return handles.move(instance, null, name);
}

/// Operation: move(parent)
pub fn call_move__1(instance: *runtime.Instance, parent: *runtime.Instance) anyerror!runtime.JSValue {
    return handles.move(instance, parent, null);
}

/// Operation: move(parent, name)
pub fn call_move__2(instance: *runtime.Instance, parent: *runtime.Instance, name: runtime.USVString) anyerror!runtime.JSValue {
    return handles.move(instance, parent, name);
}

/// Operation: queryPermission (WICG File System Access: a person's own files; Chrome alone)
pub fn call_queryPermission(instance: *runtime.Instance, descriptor: webidl.Opt(dictionaries.FileSystemHandlePermissionDescriptor)) anyerror!runtime.JSValue {
    _ = instance;
    _ = descriptor;
    return error.NotImplemented;
}

/// Operation: requestPermission (WICG File System Access: a person's own files; Chrome alone)
pub fn call_requestPermission(instance: *runtime.Instance, descriptor: webidl.Opt(dictionaries.FileSystemHandlePermissionDescriptor)) anyerror!runtime.JSValue {
    _ = instance;
    _ = descriptor;
    return error.NotImplemented;
}

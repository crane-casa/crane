//! Implementation for FileSystemEntry interface (File and Directory Entries API 7.1; src/fs/entries.zig).
//!
//! Spec: https://wicg.github.io/entries-api/#api-entry

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const entries = @import("fs").entries;

pub const State = interfaces.FileSystemEntry.State;
pub const InternalState = entries.Entry;

pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    return runtime.Instance.init(allocator, StateType, vtable, ctx);
}

pub fn deinit(instance: *runtime.Instance) void {
    entries.deinitEntry(instance);
}

/// Getter for isFile
pub fn get_isFile(instance: *runtime.Instance) anyerror!bool {
    return !try entries.isDirectory(instance);
}

/// Getter for isDirectory
pub fn get_isDirectory(instance: *runtime.Instance) anyerror!bool {
    return entries.isDirectory(instance);
}

/// Getter for name. OWNED by the binding, as every USVString result.
pub fn get_name(instance: *runtime.Instance) anyerror!runtime.USVString {
    return instance.ctx.allocator.dupe(u8, try entries.nameOf(instance));
}

/// Getter for fullPath
pub fn get_fullPath(instance: *runtime.Instance) anyerror!runtime.USVString {
    return entries.fullPath(instance, instance.ctx.allocator);
}

/// Getter for filesystem
pub fn get_filesystem(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return entries.systemOf(instance);
}

/// Operation: getParent
pub fn call_getParent(instance: *runtime.Instance, successCallback: webidl.Opt(callbacks.FileSystemEntryCallback), _: webidl.Opt(callbacks.ErrorCallback)) anyerror!void {
    return entries.getParent(instance, if (successCallback.was_passed) successCallback.value else null);
}

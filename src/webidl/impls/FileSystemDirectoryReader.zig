//! Implementation for FileSystemDirectoryReader interface (File and Directory Entries API 7.3; src/fs/entries.zig).
//!
//! Spec: https://wicg.github.io/entries-api/#api-directoryreader

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const entries = @import("fs").entries;

pub const State = interfaces.FileSystemDirectoryReader.State;
pub const InternalState = entries.Reader;

pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    return runtime.Instance.init(allocator, StateType, vtable, ctx);
}

pub fn deinit(instance: *runtime.Instance) void {
    entries.deinitReader(instance);
}

/// Operation: readEntries
pub fn call_readEntries(instance: *runtime.Instance, successCallback: callbacks.FileSystemEntriesCallback, errorCallback: webidl.Opt(callbacks.ErrorCallback)) anyerror!void {
    return entries.readEntries(instance, successCallback, if (errorCallback.was_passed) errorCallback.value else null);
}

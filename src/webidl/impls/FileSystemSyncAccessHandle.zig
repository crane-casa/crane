//! Implementation for FileSystemSyncAccessHandle interface (File System 2.6; src/fs/sync_access.zig).
//!
//! Spec: https://fs.spec.whatwg.org/#api-filesystemsyncaccesshandle

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const sync_access = @import("fs").sync_access;

pub const State = interfaces.FileSystemSyncAccessHandle.State;
pub const InternalState = sync_access.Access;

pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    return runtime.Instance.init(allocator, StateType, vtable, ctx);
}

pub fn deinit(instance: *runtime.Instance) void {
    sync_access.deinit(instance);
}

/// Operation: read (2.6.1)
pub fn call_read(instance: *runtime.Instance, buffer: typedefs.AllowSharedBufferSource, options: webidl.Opt(dictionaries.FileSystemReadWriteOptions)) anyerror!u64 {
    return sync_access.read(instance, buffer, if (options.was_passed) options.value.at else null);
}

/// Operation: write (2.6.2)
pub fn call_write(instance: *runtime.Instance, buffer: typedefs.AllowSharedBufferSource, options: webidl.Opt(dictionaries.FileSystemReadWriteOptions)) anyerror!u64 {
    return sync_access.write(instance, buffer, if (options.was_passed) options.value.at else null);
}

/// Operation: truncate (2.6.3)
pub fn call_truncate(instance: *runtime.Instance, newSize: u64) anyerror!void {
    return sync_access.truncate(instance, newSize);
}

/// Operation: getSize (2.6.4)
pub fn call_getSize(instance: *runtime.Instance) anyerror!u64 {
    return sync_access.getSize(instance);
}

/// Operation: flush (2.6.5)
pub fn call_flush(instance: *runtime.Instance) anyerror!void {
    return sync_access.flush(instance);
}

/// Operation: close (2.6.6)
pub fn call_close(instance: *runtime.Instance) anyerror!void {
    return sync_access.close(instance);
}

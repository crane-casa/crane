//! Implementation for FileSystemFileEntry interface (File and Directory Entries API 7.4; src/fs/entries.zig).
//!
//! Spec: https://wicg.github.io/entries-api/#api-fileentry

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const entries = @import("fs").entries;

pub const State = interfaces.FileSystemFileEntry.State;
pub const InternalState = struct {};

/// Operation: file
pub fn call_file(instance: *runtime.Instance, successCallback: callbacks.FileCallback, _: webidl.Opt(callbacks.ErrorCallback)) anyerror!void {
    return entries.getFile(instance, successCallback);
}

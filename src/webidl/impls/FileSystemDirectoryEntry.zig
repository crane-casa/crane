//! Implementation for FileSystemDirectoryEntry interface (File and Directory Entries API 7.2; src/fs/entries.zig).
//!
//! Spec: https://wicg.github.io/entries-api/#api-directoryentry

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const entries = @import("fs").entries;

pub const State = interfaces.FileSystemDirectoryEntry.State;
pub const InternalState = struct {};

/// Operation: createReader
pub fn call_createReader(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return entries.createReader(instance);
}

/// Operation: getFile
pub fn call_getFile(instance: *runtime.Instance, path: webidl.Opt(?runtime.USVString), options: webidl.Opt(dictionaries.FileSystemFlags), successCallback: webidl.Opt(callbacks.FileSystemEntryCallback), errorCallback: webidl.Opt(callbacks.ErrorCallback)) anyerror!void {
    return getChild(instance, .file, path, options, successCallback, errorCallback);
}

/// Operation: getDirectory
pub fn call_getDirectory(instance: *runtime.Instance, path: webidl.Opt(?runtime.USVString), options: webidl.Opt(dictionaries.FileSystemFlags), successCallback: webidl.Opt(callbacks.FileSystemEntryCallback), errorCallback: webidl.Opt(callbacks.ErrorCallback)) anyerror!void {
    return getChild(instance, .directory, path, options, successCallback, errorCallback);
}

fn getChild(instance: *runtime.Instance, want: entries.Want, path: webidl.Opt(?runtime.USVString), options: webidl.Opt(dictionaries.FileSystemFlags), success: webidl.Opt(callbacks.FileSystemEntryCallback), failure: webidl.Opt(callbacks.ErrorCallback)) anyerror!void {
    return entries.getChild(instance, want, if (path.was_passed) path.value else null, options.was_passed and (options.value.create orelse false), if (success.was_passed) success.value else null, if (failure.was_passed) failure.value else null);
}

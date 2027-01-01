//! Implementation for FileSystemDirectoryHandle interface (File System 2.4; src/fs/handles.zig, iteration.zig).
//!
//! Spec: https://fs.spec.whatwg.org/#api-filesystemdirectoryhandle

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const handles = @import("fs").handles;
const iteration = @import("fs").iteration;

pub const State = interfaces.FileSystemDirectoryHandle.State;
pub const InternalState = struct {};

/// Operation: getFileHandle (2.4.2)
pub fn call_getFileHandle(instance: *runtime.Instance, name: runtime.USVString, options: webidl.Opt(dictionaries.FileSystemGetFileOptions)) anyerror!runtime.JSValue {
    return handles.getChild(instance, name, .file, options.was_passed and options.value.create orelse false);
}

/// Operation: getDirectoryHandle (2.4.3)
pub fn call_getDirectoryHandle(instance: *runtime.Instance, name: runtime.USVString, options: webidl.Opt(dictionaries.FileSystemGetDirectoryOptions)) anyerror!runtime.JSValue {
    return handles.getChild(instance, name, .directory, options.was_passed and options.value.create orelse false);
}

/// Operation: removeEntry (2.4.4)
pub fn call_removeEntry(instance: *runtime.Instance, name: runtime.USVString, options: webidl.Opt(dictionaries.FileSystemRemoveOptions)) anyerror!runtime.JSValue {
    return handles.removeEntry(instance, name, options.was_passed and options.value.recursive orelse false);
}

/// Operation: resolve (2.4.5)
pub fn call_resolve(instance: *runtime.Instance, possibleDescendant: *runtime.Instance) anyerror!runtime.JSValue {
    return handles.resolve(instance, possibleDescendant);
}

/// Operation: entries (async iterable, 2.4.1)
pub fn call_entries(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return iteration.start(instance, .entries);
}

/// Operation: keys (async iterable, 2.4.1)
pub fn call_keys(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return iteration.start(instance, .keys);
}

/// Operation: values (async iterable, 2.4.1)
pub fn call_values(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return iteration.start(instance, .values);
}

/// The serialization steps (2.2).
pub fn serializationSteps(value: *runtime.Instance, serialized: *runtime.SerializationRecord) !void {
    return handles.serialize(value, serialized);
}

/// The deserialization steps (2.2).
pub fn deserializationSteps(serialized: *runtime.DeserializationRecord, value: *runtime.Instance, target_realm: runtime.Context) !void {
    return handles.deserialize(serialized, value, .directory, target_realm);
}

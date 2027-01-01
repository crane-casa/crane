//! Implementation for FileSystemFileHandle interface (File System 2.3; src/fs/handles.zig).
//!
//! Spec: https://fs.spec.whatwg.org/#api-filesystemfilehandle

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const handles = @import("fs").handles;

pub const State = interfaces.FileSystemFileHandle.State;
pub const InternalState = struct {};

/// Operation: getFile (2.3.1)
pub fn call_getFile(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return handles.getFile(instance);
}

/// Operation: createWritable (2.3.2)
pub fn call_createWritable(instance: *runtime.Instance, options: webidl.Opt(dictionaries.FileSystemCreateWritableOptions)) anyerror!runtime.JSValue {
    return handles.createWritable(instance, options.was_passed and options.value.keepExistingData orelse false);
}

/// Operation: createSyncAccessHandle (2.3.3), in a dedicated worker alone
pub fn call_createSyncAccessHandle(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return handles.createSyncAccessHandle(instance);
}

/// The serialization steps (2.2).
pub fn serializationSteps(value: *runtime.Instance, serialized: *runtime.SerializationRecord) !void {
    return handles.serialize(value, serialized);
}

/// The deserialization steps (2.2).
pub fn deserializationSteps(serialized: *runtime.DeserializationRecord, value: *runtime.Instance, target_realm: runtime.Context) !void {
    return handles.deserialize(serialized, value, .file, target_realm);
}

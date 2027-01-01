//! Implementation for FileSystemWritableFileStream interface (File System 2.5; src/fs/writable.zig). The stream is a WritableStream's, sink and all.
//!
//! Spec: https://fs.spec.whatwg.org/#api-filesystemwritablefilestream

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const webidl = @import("webidl");
const writable = @import("fs").writable;

pub const State = interfaces.FileSystemWritableFileStream.State;
pub const InternalState = struct {};

/// Operation: write (2.5.1)
pub fn call_write(instance: *runtime.Instance, data: typedefs.FileSystemWriteChunkType) anyerror!runtime.JSValue {
    return writable.writeOne(instance, data);
}

/// Operation: seek (2.5.2)
pub fn call_seek(instance: *runtime.Instance, position: u64) anyerror!runtime.JSValue {
    return writable.writeOne(instance, .{ .write_params = .{ .type = ._seek_, .position = webidl.Opt(?u64).passed(position) } });
}

/// Operation: truncate (2.5.3)
pub fn call_truncate(instance: *runtime.Instance, size: u64) anyerror!runtime.JSValue {
    return writable.writeOne(instance, .{ .write_params = .{ .type = ._truncate_, .size = webidl.Opt(?u64).passed(size) } });
}

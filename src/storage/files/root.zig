//! The files of a site (File System, https://fs.spec.whatwg.org/; GitHub #273): what the interfaces of src/fs ask.

pub const store = @import("store.zig");
pub const FileStore = store.FileStore;
pub const Bound = store.Bound;
pub const calls = @import("calls.zig");
pub const FileChannel = @import("away.zig").FileChannel;
pub const FileRelay = @import("away.zig").FileRelay;

//! File System (https://fs.spec.whatwg.org/; GitHub #273): what FileSystemHandle, its two heirs and FileSystemWritableFileStream do. The files
//! themselves, their names and their locks are storage.files', one for every page and worker of a browser context; here is what a realm has of
//! them: the locator that a handle is, the promise of each step, the stream's sink, and the bytes of a File.
//!
//! Left out, with who has it: a person's own files (showOpenFilePicker and what goes with it: Chrome alone, WICG File System Access).

pub const handles = @import("handles.zig");
pub const Locator = handles.Locator;
pub const iteration = @import("iteration.zig");
pub const writable = @import("writable.zig");
pub const sync_access = @import("sync_access.zig");
pub const entries = @import("entries.zig");
pub const environmentEnded = @import("steps.zig").environmentEnded;

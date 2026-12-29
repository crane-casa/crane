//! HTML 7.4.6.5, step 2 of "save persisted state" and of "restore persisted state": what a page's form controls held.
//! TODO(lane anew): written anew from the standard. Who calls what: joint history saves as a document is left
//! (HTMLIFrameElement's commit), a back/forward traversal gives the new document the entry's bytes, Document asks for the
//! restore when its parser has finished and, at the latest, behind its window's load event and before pageshow.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Instance = @import("runtime").Instance;

/// "Save persisted state" step 2: the state of `document`'s controls as bytes that `allocator` owns; null when there is none.
pub fn save(allocator: Allocator, document: *Instance) Allocator.Error!?[]u8 {
    _ = allocator;
    _ = document;
    @panic("TODO: written anew");
}

/// "Restore persisted state" step 2: once, for a document that a traversal gave a state, while it is fully active.
pub fn restoreAll(document: *Instance) void {
    _ = document;
    @panic("TODO: written anew");
}

/// Whether `document` has a state that waits for its controls.
pub fn hasStates(document: *Instance) bool {
    _ = document;
    @panic("TODO: written anew");
}

/// For the document that a back/forward traversal made: `bytes`, its entry's persisted user state, are for its controls.
pub fn setStateForNewControls(document: *Instance, bytes: []const u8) void {
    _ = document;
    _ = bytes;
    @panic("TODO: written anew");
}

/// The document's parser has finished: its controls get their state in a task, if a traversal gave it one.
pub fn scheduleRestore(document: *Instance) void {
    _ = document;
    @panic("TODO: written anew");
}

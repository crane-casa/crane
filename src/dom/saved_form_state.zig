//! The state that a document made by a back/forward traversal holds for its form controls until they have it (HTML 7.4.1
//! "persisted user state", 7.4.6.5). The document owns it (dom.document_state, its interaction state).
//! TODO(lane anew): written anew from the standard, with src/html/forms/form_state.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");

pub const Saved = struct {
    pub fn destroy(self: *Saved) void {
        _ = self;
        @panic("TODO: written anew");
    }
};

/// `document`'s state, if a traversal gave it one that has not been given back yet.
pub fn of(document: *runtime.Instance) ?*Saved {
    _ = document;
    @panic("TODO: written anew");
}

/// Gives `document` the state that `bytes` hold, in place of any that it had.
pub fn set(document: *runtime.Instance, bytes: []const u8) Allocator.Error!void {
    _ = document;
    _ = bytes;
    @panic("TODO: written anew");
}

/// `document`'s controls have had their turn.
pub fn release(document: *runtime.Instance) void {
    _ = document;
    @panic("TODO: written anew");
}

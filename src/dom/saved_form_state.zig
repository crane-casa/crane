//! What a document that a back/forward traversal made still has to give its form controls: its history entry's persisted user state (HTML 7.4.1), from when
//! the document is made until its controls have had their turn (7.4.6.5, "restore persisted state"). The document owns it (dom.document_state, its
//! interaction state). What the bytes say is html's (html/forms/form_state.zig), which wrote them and reads them.
//! Written from HTML 7.4.1 and 7.4.6.5.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const document_state = @import("document_state.zig");

pub const Saved = struct {
    allocator: Allocator,
    /// OWNED: a copy, as the entry may be given another state while this one waits.
    bytes: []u8,

    pub fn destroy(self: *Saved) void {
        const allocator = self.allocator;
        allocator.free(self.bytes);
        allocator.destroy(self);
    }
};

/// `document`'s state, if a traversal gave it one that has not been given back yet.
pub fn of(document: *runtime.Instance) ?*Saved {
    return (placeOf(document) orelse return null).*;
}

/// Gives `document` the state that `bytes` hold, in place of any that it had.
pub fn set(document: *runtime.Instance, bytes: []const u8) Allocator.Error!void {
    const state = document_state.Registry.get(document) orelse return;
    const allocator = state.allocator;
    const saved = try allocator.create(Saved);
    errdefer allocator.destroy(saved);
    saved.* = .{ .allocator = allocator, .bytes = try allocator.dupe(u8, bytes) };
    errdefer allocator.free(saved.bytes);
    const shared = try state.ensureInteractionState();
    if (shared.saved_form_state) |old| old.destroy();
    shared.saved_form_state = saved;
}

/// `document`'s controls have had their turn.
pub fn release(document: *runtime.Instance) void {
    const saved = take(document) orelse return;
    saved.destroy();
}

/// `document`'s state, the caller's to destroy from here on.
pub fn take(document: *runtime.Instance) ?*Saved {
    const place = placeOf(document) orelse return null;
    defer place.* = null;
    return place.*;
}

fn placeOf(document: *runtime.Instance) ?*?*Saved {
    const state = document_state.Registry.get(document) orelse return null;
    const shared = state.interaction_state orelse return null;
    return &shared.saved_form_state;
}
